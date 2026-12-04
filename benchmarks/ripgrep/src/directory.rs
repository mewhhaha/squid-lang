//! Directory visits with an open parent descriptor for Linux hosts.

use std::ffi::{CStr, CString, OsStr};
use std::fs::{self, File};
use std::io::{self, ErrorKind, Write};
use std::mem::MaybeUninit;
use std::os::fd::{AsRawFd, BorrowedFd, FromRawFd};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::ptr::NonNull;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;

pub(crate) enum Name<'a> {
    Root(&'a Path),
    Child(&'a Path, &'a OsStr),
}

impl Name<'_> {
    pub(crate) fn write_to(&self, out: &mut impl Write) -> io::Result<()> {
        match self {
            Self::Root(path) => out.write_all(path.as_os_str().as_bytes()),
            Self::Child(parent, name) => {
                let parent = parent.as_os_str().as_bytes();
                out.write_all(parent)?;
                if !parent.is_empty() && parent.last() != Some(&b'/') {
                    out.write_all(b"/")?;
                }
                out.write_all(name.as_bytes())
            }
        }
    }
}

pub(crate) trait Visitor {
    fn file(&mut self, name: Name<'_>, file: File) -> io::Result<()>;
    fn finish(&mut self) -> io::Result<()>;
}

struct Directory(NonNull<libc::DIR>);

impl Directory {
    fn open(path: &Path) -> io::Result<Self> {
        let path = CString::new(path.as_os_str().as_bytes())?;
        // opendir owns the resulting directory stream until closedir.
        let pointer = unsafe { libc::opendir(path.as_ptr()) };
        NonNull::new(pointer)
            .map(Self)
            .ok_or_else(io::Error::last_os_error)
    }

    fn descriptor(&self) -> io::Result<libc::c_int> {
        // The stream is still open and is exclusively used by this worker.
        let fd = unsafe { libc::dirfd(self.0.as_ptr()) };
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(fd)
    }

    fn next(&mut self) -> io::Result<Option<(&CStr, u8)>> {
        loop {
            // Clear thread-local errno to distinguish end of directory from
            // an error. The returned entry is borrowed until the next read.
            let (entry, errno) = unsafe {
                *libc::__errno_location() = 0;
                let entry = libc::readdir(self.0.as_ptr());
                (entry, *libc::__errno_location())
            };
            if entry.is_null() {
                if errno == 0 {
                    return Ok(None);
                }
                if errno == libc::EINTR {
                    continue;
                }
                return Err(io::Error::from_raw_os_error(errno));
            }
            // Read only the fields returned by readdir. The directory
            // record is variable-sized and its name is NUL terminated.
            let (name, kind) = unsafe {
                let name = CStr::from_ptr((&raw const (*entry).d_name).cast());
                (name, (&raw const (*entry).d_type).read())
            };
            return Ok(Some((name, kind)));
        }
    }
}

impl Drop for Directory {
    fn drop(&mut self) {
        unsafe { libc::closedir(self.0.as_ptr()) };
    }
}

fn file_kind(fd: libc::c_int, name: &CStr) -> io::Result<u8> {
    let mut info = MaybeUninit::<libc::stat>::uninit();
    let result = unsafe {
        libc::fstatat(
            fd,
            name.as_ptr(),
            info.as_mut_ptr(),
            libc::AT_SYMLINK_NOFOLLOW,
        )
    };
    if result < 0 {
        return Err(io::Error::last_os_error());
    }
    let kind = unsafe { info.assume_init() }.st_mode & libc::S_IFMT;
    Ok(match kind {
        libc::S_IFDIR => libc::DT_DIR,
        libc::S_IFREG => libc::DT_REG,
        _ => libc::DT_UNKNOWN,
    })
}

fn open_child(fd: libc::c_int, name: &CStr) -> io::Result<File> {
    loop {
        let child = unsafe {
            libc::openat(
                fd,
                name.as_ptr(),
                libc::O_RDONLY | libc::O_CLOEXEC | libc::O_LARGEFILE,
            )
        };
        if child >= 0 {
            return Ok(unsafe { File::from_raw_fd(child) });
        }
        let error = io::Error::last_os_error();
        if error.kind() != ErrorKind::Interrupted {
            return Err(error);
        }
    }
}

const FILES_PER_BATCH: usize = 4;

struct DirectoryJob {
    path: PathBuf,
    root: bool,
}

struct Parent {
    file: File,
    path: PathBuf,
}

struct FileBatch {
    parent: Arc<Parent>,
    names: Vec<u8>,
}

enum Job {
    Directory(DirectoryJob),
    Files(FileBatch),
}

fn child(fd: libc::c_int, path: &Path, name: &CStr, visitor: &mut impl Visitor) -> io::Result<()> {
    let basename = OsStr::from_bytes(name.to_bytes());
    let file = open_child(fd, name).map_err(|error| {
        io::Error::new(
            error.kind(),
            format!("{}: {error}", path.join(basename).display()),
        )
    })?;
    visitor.file(Name::Child(path, basename), file)
}

fn names(bytes: &[u8]) -> impl Iterator<Item = &CStr> {
    bytes.split_inclusive(|&byte| byte == 0).map(|name| {
        // Only complete NUL-terminated names from readdir are stored in a batch.
        unsafe { CStr::from_bytes_with_nul_unchecked(name) }
    })
}

fn submit_files(
    work: &Work,
    parent: &mut Option<Arc<Parent>>,
    fd: libc::c_int,
    path: &Path,
    names: Vec<u8>,
) -> io::Result<()> {
    if parent.is_none() {
        // The worker still owns the live directory stream. Duplicate its
        // descriptor once so queued batches can outlive enumeration.
        let owned = unsafe { BorrowedFd::borrow_raw(fd) }.try_clone_to_owned()?;
        *parent = Some(Arc::new(Parent {
            file: File::from(owned),
            path: path.to_path_buf(),
        }));
    }
    work.submit(Job::Files(FileBatch {
        parent: Arc::clone(parent.as_ref().unwrap()),
        names,
    }));
    Ok(())
}

fn visit(
    job: Job,
    visitor: &mut impl Visitor,
    children: &mut Vec<Job>,
    work: Option<&Work>,
) -> io::Result<()> {
    let job = match job {
        Job::Directory(job) => job,
        Job::Files(batch) => {
            for name in names(&batch.names) {
                child(
                    batch.parent.file.as_raw_fd(),
                    &batch.parent.path,
                    name,
                    visitor,
                )?;
            }
            return Ok(());
        }
    };
    if job.root {
        if job.path == Path::new("-") {
            return Ok(());
        }
        let kind = fs::metadata(&job.path)?.file_type();
        if kind.is_file() {
            return visitor.file(Name::Root(&job.path), File::open(&job.path)?);
        }
        if !kind.is_dir() {
            return Ok(());
        }
    }
    let mut directory = Directory::open(&job.path).map_err(|error| {
        io::Error::new(error.kind(), format!("{}: {error}", job.path.display()))
    })?;
    let fd = directory.descriptor()?;
    let mut parent = None;
    let mut packed = Vec::new();
    let mut remaining = 0;
    let mut share = false;
    while let Some((name, kind)) = directory.next()? {
        if matches!(name.to_bytes(), b"." | b"..") {
            continue;
        }
        let kind = if kind == libc::DT_UNKNOWN {
            file_kind(fd, name)?
        } else {
            kind
        };
        if kind == libc::DT_DIR {
            let path = OsStr::from_bytes(name.to_bytes());
            let next = Job::Directory(DirectoryJob {
                path: job.path.join(path),
                root: false,
            });
            if let Some(work) = work {
                work.submit(next);
            } else {
                children.push(next);
            }
        } else if kind == libc::DT_REG {
            if remaining == 0 {
                remaining = FILES_PER_BATCH;
                share = work.is_some_and(Work::needs_files);
            }
            remaining -= 1;
            if share {
                packed.extend_from_slice(name.to_bytes_with_nul());
                if remaining == 0 {
                    submit_files(
                        work.unwrap(),
                        &mut parent,
                        fd,
                        &job.path,
                        std::mem::take(&mut packed),
                    )?;
                }
            } else {
                child(fd, &job.path, name, visitor)?;
            }
        }
    }
    let mut remaining_names = names(&packed).peekable();
    while let Some(name) = remaining_names.next() {
        if remaining_names.peek().is_some()
            && let Some(work) = work.filter(|work| work.needs_files())
        {
            submit_files(
                work,
                &mut parent,
                fd,
                &job.path,
                name.to_bytes_with_nul().to_vec(),
            )?;
        } else {
            child(fd, &job.path, name, visitor)?;
        }
    }
    Ok(())
}

#[derive(Default)]
struct Queue {
    ready: Vec<Job>,
    active: usize,
    cancelled: bool,
}

struct Work {
    workers: usize,
    needs_files: AtomicBool,
    queue: Mutex<Queue>,
    available: Condvar,
}

impl Work {
    fn next(&self) -> Option<Job> {
        let mut queue = self.queue.lock().unwrap();
        loop {
            if queue.cancelled {
                return None;
            }
            if let Some(job) = queue.ready.pop() {
                queue.active += 1;
                return Some(job);
            }
            if queue.active == 0 {
                return None;
            }
            queue = self.available.wait(queue).unwrap();
        }
    }

    fn needs_files(&self) -> bool {
        self.needs_files.load(Ordering::Relaxed)
    }

    fn update_demand(&self, queue: &Queue) {
        // Batches help balance the work. The queue lock still protects
        // submissions, cancellation and all job accounting.
        let needs_files = !queue.cancelled && queue.active + queue.ready.len() < self.workers + 1;
        if self.needs_files.load(Ordering::Relaxed) != needs_files {
            self.needs_files.store(needs_files, Ordering::Relaxed);
        }
    }

    fn submit(&self, job: Job) {
        let mut queue = self.queue.lock().unwrap();
        if !queue.cancelled {
            queue.ready.push(job);
            self.update_demand(&queue);
            self.available.notify_one();
        }
    }

    fn done(&self, failed: bool) {
        let mut queue = self.queue.lock().unwrap();
        queue.active -= 1;
        if failed {
            queue.cancelled = true;
        }
        self.update_demand(&queue);
        if queue.active == 0 || failed {
            self.available.notify_all();
        }
    }
}

pub(crate) fn walk<V: Visitor>(
    roots: Vec<PathBuf>,
    threads: usize,
    create: impl Fn() -> V + Sync,
) -> io::Result<()> {
    let mut ready: Vec<_> = roots
        .into_iter()
        .rev()
        .map(|path| Job::Directory(DirectoryJob { path, root: true }))
        .collect();
    if threads == 1 {
        let mut visitor = create();
        while let Some(job) = ready.pop() {
            visit(job, &mut visitor, &mut ready, None)?;
        }
        return visitor.finish();
    }

    let work = Work {
        workers: threads,
        needs_files: AtomicBool::new(ready.len() <= threads),
        queue: Mutex::new(Queue {
            ready,
            ..Queue::default()
        }),
        available: Condvar::new(),
    };
    let worker = || -> io::Result<()> {
        let mut visitor = create();
        let mut children = Vec::new();
        while let Some(job) = work.next() {
            let result = visit(job, &mut visitor, &mut children, Some(&work));
            work.done(result.is_err());
            result?;
        }
        if !work.queue.lock().unwrap().cancelled {
            visitor.finish()?;
        }
        Ok(())
    };
    thread::scope(|scope| {
        let mut workers = Vec::with_capacity(threads - 1);
        for _ in 1..threads {
            workers.push(scope.spawn(&worker));
        }
        let mut result = worker();
        for other in workers {
            result = result.and(other.join().unwrap());
        }
        result
    })
}
