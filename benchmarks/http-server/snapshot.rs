//! Immutable files for the HTTP case study. Unknown paths retain the upstream handler.

use bytes::Bytes;
use headers::{HeaderValue, LastModified};
use hyper::{Body, Method, Request, Response, StatusCode};
use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use crate::fs::path::sanitize_path;
use crate::mem_cache::cache::{MemFile, PreparedFileHeader};
use crate::static_files::{HandleOpts, StaticFileResponse};

pub(crate) struct Asset {
    pub(crate) path: PathBuf,
    content_type: HeaderValue,
    modified: Option<LastModified>,
    cached: OnceLock<std::io::Result<MemFile>>,
    prepared: OnceLock<PreparedFileHeader>,
}

impl Asset {
    pub(crate) fn file(&self) -> Result<&MemFile, &std::io::Error> {
        self.cached
            .get_or_init(|| {
                let bytes = Bytes::from(std::fs::read(&self.path)?);
                Ok(MemFile::new(
                    bytes,
                    self.content_type.clone(),
                    self.modified,
                ))
            })
            .as_ref()
    }

    pub(crate) fn respond(
        &'static self,
        file: &'static MemFile,
        req: &mut Request<Body>,
    ) -> Result<Response<Body>, StatusCode> {
        let header = self.prepared.get_or_init(|| file.prepare_file_header());
        file.response_from_header(header, req)
    }
}

struct Snapshot {
    root: PathBuf,
    files: Vec<Asset>,
    rust_index: Option<HashMap<String, usize>>,
    cache_misses: bool,
}

impl Snapshot {
    fn load(root: &Path) -> crate::Result<Self> {
        let selected = std::env::var_os("HTTP_ASSET_MANIFEST")
            .ok_or_else(|| anyhow::anyhow!("missing HTTP_ASSET_MANIFEST"))?;
        let text = std::fs::read_to_string(selected)?;
        let root = root.canonicalize()?;
        let mut files = Vec::new();
        let mut rust_index = std::env::var_os("SQUID_HTTP_MODULE")
            .is_none()
            .then(HashMap::new);
        for key in text.lines() {
            anyhow::ensure!(
                key.split('/').all(|s| !s.is_empty() && !s.starts_with('.')),
                "asset keys must be visible relative paths"
            );
            let path = root.join(key);
            anyhow::ensure!(
                path.canonicalize()? == path,
                "asset keys must resolve without symlinks"
            );
            let metadata = path.metadata()?;
            anyhow::ensure!(metadata.is_file(), "expected a regular file");
            let modified = metadata
                .modified()
                .ok()
                .filter(|&t| t != std::time::UNIX_EPOCH)
                .map(LastModified::from);
            let mime = mime_guess::from_path(&path).first_or_octet_stream();
            let content_type = HeaderValue::from_str(mime.essence_str())?;
            if let Some(index) = &mut rust_index {
                index.insert(key.to_owned(), files.len());
            }
            files.push(Asset {
                path,
                content_type,
                modified,
                cached: OnceLock::new(),
                prepared: OnceLock::new(),
            });
        }
        Ok(Self {
            root,
            files,
            rust_index,
            cache_misses: std::env::var_os("HTTP_IMMUTABLE_MISSES")
                .is_some_and(|value| value == "1"),
        })
    }

    fn index(&self, path: &str) -> Result<Option<usize>, StatusCode> {
        let Some(index) = &self.rust_index else {
            return super::squid_path::catalog_index(path);
        };
        if !path.as_bytes().contains(&b'%')
            && let Some(hit) = index.get(path.trim_start_matches('/'))
        {
            return Ok(Some(*hit));
        }
        let normalized = sanitize_path(Path::new(""), path)?;
        Ok(normalized.to_str().and_then(|key| index.get(key).copied()))
    }
}

static SNAPSHOT: OnceLock<Result<Snapshot, String>> = OnceLock::new();

const MISS_CAPACITY: usize = 256;
const MAX_MISS_PATH: usize = 2048;

thread_local! {
    static MISSING: RefCell<HashSet<Box<str>>> = RefCell::new(HashSet::new());
}

fn cache_misses_for(base: &Path) -> bool {
    SNAPSHOT
        .get()
        .and_then(|state| state.as_ref().ok())
        .is_some_and(|state| state.cache_misses && state.root == base)
}

pub(crate) fn is_known_missing(base: &Path, path: &str) -> bool {
    cache_misses_for(base) && MISSING.with(|entries| entries.borrow().contains(path))
}

fn absent(path: &Path) -> bool {
    matches!(
        path.symlink_metadata().map_err(|error| error.kind()),
        Err(std::io::ErrorKind::NotFound | std::io::ErrorKind::NotADirectory)
    )
}

pub(crate) fn remember_missing(base: &Path, path: &str) {
    if path.len() > MAX_MISS_PATH || !cache_misses_for(base) {
        return;
    }
    let Ok(mut file) = sanitize_path(base, path) else {
        return;
    };
    if !absent(&file) {
        return;
    }
    let Some(name) = file.file_name() else {
        return;
    };
    // The upstream handler also tries the .html sibling of an absent path.
    let mut html = name.to_os_string();
    html.push(".html");
    file.set_file_name(html);
    if !absent(&file) {
        return;
    }
    MISSING.with(|entries| {
        let mut entries = entries.borrow_mut();
        if entries.len() >= MISS_CAPACITY {
            entries.clear();
        }
        entries.insert(path.into());
    });
}

pub(crate) fn find_asset(base: &Path, path: &str) -> Result<Option<&'static Asset>, StatusCode> {
    let loaded = SNAPSHOT.get_or_init(|| Snapshot::load(base).map_err(|e| e.to_string()));
    let snapshot = loaded.as_ref().map_err(|error| {
        tracing::error!(%error, "failed to load immutable asset snapshot");
        StatusCode::INTERNAL_SERVER_ERROR
    })?;
    if base != snapshot.root {
        return Ok(None);
    }
    let Some(index) = snapshot.index(path)? else {
        return Ok(None);
    };
    snapshot
        .files
        .get(index)
        .map(Some)
        .ok_or(StatusCode::INTERNAL_SERVER_ERROR)
}

pub(crate) fn lookup(opts: &HandleOpts<'_>) -> Result<Option<StaticFileResponse>, StatusCode> {
    if opts.compression_static || !matches!(*opts.method, Method::GET | Method::HEAD) {
        return Ok(None);
    }
    let Some(asset) = find_asset(opts.base_path, opts.uri_path)? else {
        return Ok(None);
    };
    let file = asset.file().map_err(|error| {
        tracing::error!(path = %asset.path.display(), %error, "failed to load immutable asset");
        StatusCode::INTERNAL_SERVER_ERROR
    })?;
    Ok(Some(StaticFileResponse {
        resp: file.response_body(opts.headers)?,
        file_path: asset.path.clone(),
    }))
}
