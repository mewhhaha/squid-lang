use super::helpers::*;
use squid_cli::project_client::Frame;
use squid_cli::test_harness::validate_wasm;
use std::fs;

const JSON_ANSWER: &str =
    "import * as config from \"./data.json\"\nio const answer = (config.value).answer\n";

fn fields(value: &JsonValue, names: &[&str]) {
    let keys: Vec<_> = value
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    let mut expected = names.to_vec();
    expected.sort_unstable();
    assert_eq!(keys, expected);
}

fn definition(peer: &WirePeer, name: &str, kind: &str) -> JsonValue {
    object([
        ("module", peer.path(&format!("{name}.sq")).into()),
        ("path", peer.path(name).into()),
        ("kind", kind.into()),
    ])
}

fn reference(peer: &WirePeer, name: &str, media_type: &str) -> JsonValue {
    let mut mapping = definition(peer, name, "reference");
    mapping.put("type", "Content");
    mapping.put("export", "content");
    mapping.put("mediaType", media_type);
    mapping
}

fn imports(mappings: impl IntoIterator<Item = JsonValue>) -> JsonValue {
    object([("imports", JsonValue::Array(mappings.into_iter().collect()))])
}

fn success<'a>(frame: &'a Frame, answers: &[(&str, AbiValue)]) -> &'a [u8] {
    let meta = &frame.metadata;
    assert_eq!(meta.field("success").as_bool(), Some(true), "{meta:?}");
    fields(
        meta,
        &[
            "kind",
            "id",
            "epoch",
            "revision",
            "success",
            "stats",
            "wasmBytes",
            "assets",
            "assetDependencies",
            "assetStats",
        ],
    );
    let wasm_size = meta.number("wasmBytes") as usize;
    assert!((1..=frame.payload.len()).contains(&wasm_size));
    fields(
        meta.field("assetStats"),
        &["parsed", "reused", "inputBytes", "generatedBytes"],
    );
    for value in meta.field("assetStats").as_object().unwrap().values() {
        assert!(value.as_u64().is_some_and(|n| n <= 9_007_199_254_740_991));
    }
    let mut end = wasm_size;
    for (index, item) in meta.array("assets").iter().enumerate() {
        fields(
            item,
            &["id", "path", "mediaType", "sha256", "start", "length"],
        );
        assert_eq!(item.number("id"), index as u64 + 1);
        assert_eq!(item.number("start"), end as u64);
        let length = item.number("length") as usize;
        assert!(length <= frame.payload.len() - end);
        assert!(item.string("path").starts_with('/'));
        assert!(!item.string("mediaType").is_empty());
        assert_eq!(
            item.string("sha256"),
            sha256(&frame.payload[end..end + length])
        );
        end += length;
    }
    assert_eq!(end, frame.payload.len());
    let mut paths = Vec::new();
    for item in meta.array("assetDependencies") {
        fields(item, &["path", "sha256"]);
        let path = item.string("path");
        assert!(path.starts_with('/'));
        let sha = item.field("sha256");
        assert!(
            *sha == JsonValue::Null
                || sha.as_str().is_some_and(|s| s.len() == 64
                    && s.bytes()
                        .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)))
        );
        paths.push(path);
    }
    assert!(paths.is_sorted());
    let wasm = &frame.payload[..wasm_size];
    validate_wasm(wasm).unwrap();
    let guest = GuestInstance::new(wasm).unwrap();
    for (name, expected) in answers {
        let wtime_runtime::External::Global(global) = guest
            .runtime
            .instance
            .export(&guest.runtime.store, name)
            .unwrap()
        else {
            panic!("expected exported global {name}")
        };
        let raw = guest.runtime.store.get_global(global).unwrap();
        match (raw, expected) {
            (wtime_runtime::Value::I32(raw), AbiValue::U32(expected)) => {
                assert_eq!(raw as u32, *expected, "{name}")
            }
            (wtime_runtime::Value::F32(raw), AbiValue::F32(expected)) => {
                assert_eq!(raw, expected.to_bits(), "{name}")
            }
            (raw, expected) => panic!("{name}: expected {expected:?}, got {raw:?}"),
        }
    }
    wasm
}

fn answer(frame: &Frame, value: u32) -> &[u8] {
    success(frame, &[("answer", AbiValue::U32(value))])
}

fn rejection<'a>(frame: &'a Frame, code: &str, stage: &str) -> &'a JsonValue {
    let meta = &frame.metadata;
    fields(
        meta,
        &["kind", "id", "epoch", "revision", "success", "diagnostics"],
    );
    assert_eq!(meta.field("success").as_bool(), Some(false));
    assert!(frame.payload.is_empty());
    let [diag] = meta.array("diagnostics") else {
        panic!("expected one diagnostic: {meta:?}")
    };
    fields(
        diag,
        &[
            "filename",
            "stage",
            "code",
            "start",
            "end",
            "message",
            "offset_encoding",
            "utf16",
            "details",
        ],
    );
    assert_eq!(diag.string("stage"), stage, "{diag:?}");
    assert_eq!(diag.string("code"), code, "{diag:?}");
    assert_eq!(diag.string("offset_encoding"), "utf8_bytes");
    assert!(diag.number("start") <= diag.number("end"));
    assert!(diag.number("end") <= 9_007_199_254_740_991);
    assert_eq!(diag.field("utf16"), &JsonValue::Null);
    assert_eq!(diag.field("details"), &JsonValue::Null);
    diag
}

fn stat(frame: &Frame, name: &str) -> u64 {
    frame.metadata.field("assetStats").number(name)
}

#[test]
fn all_readers_execute_real_wasm_and_reuse_inputs() {
    let mut peer = WirePeer::spawn();
    let inputs = [
        ("data.json", "json", r#"{"answer":20}"#),
        (
            "catalog.json",
            "catalog",
            r#"{"meshes":["first.mesh.json","second.mesh.json"],"materials":[],"sounds":[]}"#,
        ),
        ("text.json", "text", r#"{"greeting":"å…","lines":["a",""]}"#),
        (
            "shader.wgsl",
            "wgsl",
            "alias Scalar=f32; struct Parameters { gain:Scalar } const count=1u+21u; const skipped:u32=2;",
        ),
    ];
    for (path, _, input) in inputs {
        peer.write(path, input);
    }
    peer.write(
        "main.sq",
        r#"import * as config from "./data.json"
import * as catalog from "./catalog.json"
import * as words from "./text.json"
import * as shader from "./shader.wgsl"
io const answer = @u32.add (config.value).answer shader.count
io const mesh = (catalog.meshes).second
io const letter = do:
  let greeting = (words.text).greeting
  break if @u32.lt 0 (@array.length greeting) then @array.get greeting 0 else 0
"#,
    );
    let mut config = imports(
        inputs
            .iter()
            .map(|(path, kind, _)| definition(&peer, path, kind)),
    );
    config.put("roots", JsonValue::Array(vec![]));
    peer.open(Some(config));
    let built = peer.build(&[], &[]);
    success(
        &built,
        &[
            ("answer", 42u32.into_abi()),
            ("mesh", 1u32.into_abi()),
            ("letter", 229u32.into_abi()),
        ],
    );
    assert!(built.metadata.array("assets").is_empty());
    assert_eq!(stat(&built, "parsed"), 4);
    let dependencies = built.metadata.array("assetDependencies");
    assert_eq!(dependencies.len(), 4);
    for (path, _, input) in inputs {
        let item = dependencies
            .iter()
            .find(|item| item.string("path") == peer.path(path))
            .unwrap();
        assert_eq!(item.string("sha256"), sha256(input.as_bytes()));
    }
    let retained = peer.build(&[], &[]);
    answer(&retained, 42);
    assert_eq!(stat(&retained, "reused"), 4);
    assert_eq!(stat(&retained, "parsed"), 0);
    assert_eq!(retained.payload, built.payload);
    peer.close();
}

#[test]
fn source_and_asset_decimals_round_in_declared_precision() {
    use std::fmt::Write as _;
    let mut peer = WirePeer::spawn();
    let cases = [
        ("short", "0.1"),
        ("integer_limit", "16777216e-10"),
        ("larger_integer", "16777217e-10"),
        ("scale_limit", "7654321e10"),
        ("wider_scale", "7654321e11"),
        ("long_digits", "123456789012345e-22"),
        ("long_scale", "123456789012345e-23"),
        ("small", "1e-45"),
        ("above", "1.0000000596046447753906250001"),
    ];
    let mut source = String::from("import * as shader from \"./values.wgsl\"\n");
    let mut shader = String::new();
    let mut answers = Vec::new();
    for (name, literal) in cases {
        writeln!(
            source,
            "io const src_{name} = {literal}\nio const asset_{name} = shader.{name}"
        )
        .unwrap();
        writeln!(shader, "const {name}: f32 = {literal};").unwrap();
        let via_f64 = literal.parse::<f64>().unwrap() as f32;
        // The last literal is above the binary32 midpoint but rounds to the
        // midpoint in binary64, which WGSL's asset reader converts from.
        let source_value = if name == "above" {
            1.0 + f32::EPSILON
        } else {
            via_f64
        };
        answers.push((format!("src_{name}"), source_value.into_abi()));
        answers.push((format!("asset_{name}"), via_f64.into_abi()));
    }
    peer.write("main.sq", source);
    peer.write("values.wgsl", shader);
    let mut config = imports([definition(&peer, "values.wgsl", "wgsl")]);
    config.put("roots", JsonValue::Array(vec![]));
    peer.open(Some(config));
    let answers: Vec<_> = answers
        .iter()
        .map(|(name, value)| (name.as_str(), value.clone()))
        .collect();
    success(&peer.build(&[], &[]), &answers);
    peer.close();
}

#[test]
fn mixed_partitions_recover_from_rejected_edits_and_deletion() {
    let mut peer = WirePeer::spawn();
    let path = peer.write("data.json", br#"{"answer":42}"#);
    let entry = peer.entry.clone();
    let sources = [(&*entry, Some(JSON_ANSWER.as_bytes()))];
    peer.open(Some(imports([definition(&peer, "data.json", "json")])));
    let original = peer.build(&sources, &[]);
    let wasm = answer(&original, 42);
    let edited = peer.build(&sources, &[(&path, Some(br#"{"answer":43}"#))]);
    answer(&edited, 43);
    assert_eq!(stat(&edited, "parsed"), 1);
    assert_eq!(fs::read(&path).unwrap(), br#"{"answer":42}"#);
    rejection(
        &peer.build(&sources, &[(&path, Some(b"{"))]),
        "asset_json",
        "asset",
    );
    rejection(
        &peer.build(&sources, &[(&path, None)]),
        "asset_missing",
        "asset",
    );
    let failed = peer.build(
        &[(&entry, Some(b"io const answer: U32 = true\n"))],
        &[(&path, Some(br#"{"answer":44}"#))],
    );
    assert_eq!(failed.metadata.field("success").as_bool(), Some(false));
    assert_ne!(
        failed.metadata.array("diagnostics")[0].string("stage"),
        "asset"
    );
    let unchanged = peer.build(&sources, &[(&path, Some(br#"{"answer":43}"#))]);
    answer(&unchanged, 43);
    assert_eq!(stat(&unchanged, "reused"), 1);
    fs::remove_file(&path).unwrap();
    rejection(&peer.build(&sources, &[]), "asset_input", "asset");
    let recovered = peer.build(&sources, &[(&path, Some(br#"{"answer":42}"#))]);
    assert_eq!(answer(&recovered, 42), wasm);
    assert_eq!(
        &original.payload[..original.metadata.number("wasmBytes") as usize],
        wasm
    );
    peer.close();
}

#[test]
fn binary_content_handles_are_deterministic_and_frames_are_owned() {
    let mut peer = WirePeer::spawn();
    let (a, b) = ([0u8, 255, 254], []);
    let a_path = peer.write("a.bin", a);
    let b_path = peer.write("b.bin", b);
    let mapping = |name| reference(&peer, name, "application/octet-stream");
    let mut alias = mapping("a.bin");
    alias.put("module", peer.path("alias.sq"));
    peer.open(Some(imports([mapping("b.bin"), mapping("a.bin"), alias])));
    let entry = peer.entry.clone();
    let source = r#"import * as a from "./a.bin"
import * as alias from "./alias"
io const answer = case a.content of
  $a.Content id => id
io const same = case alias.content of
  $alias.Content id => id
"#;
    let sources = [(&*entry, Some(source.as_bytes()))];
    let first = peer.build(&sources, &[(&a_path, Some(&a)), (&b_path, Some(&b))]);
    success(
        &first,
        &[("answer", 1u32.into_abi()), ("same", 1u32.into_abi())],
    );
    assert_eq!(
        first
            .metadata
            .array("assets")
            .iter()
            .map(|item| item.string("path"))
            .collect::<Vec<_>>(),
        [a_path.as_str(), b_path.as_str()]
    );
    let owned = first.payload.clone();
    let bytes = [9u8, 8, 7];
    let mut second = peer.build(&sources, &[(&a_path, Some(&bytes))]);
    answer(&second, 1);
    assert_eq!(first.payload, owned);
    let item = &second.metadata.array("assets")[0];
    let start = item.number("start") as usize;
    assert_eq!(
        &second.payload[start..start + item.number("length") as usize],
        bytes
    );
    second.payload.fill(17);
    let third = peer.build(&sources, &[]);
    answer(&third, 1);
    assert_eq!(first.payload, owned);
    assert_eq!(third.payload, first.payload);
    assert_eq!(third.metadata.array("assetDependencies").len(), 2);
    peer.close();
}

#[test]
fn root_discovery_reacquires_additions_removals_and_overrides() {
    let mut peer = WirePeer::spawn();
    fs::create_dir(peer.path("assets")).unwrap();
    peer.open(Some(object([(
        "roots",
        JsonValue::Array(vec![peer.path("").into()]),
    )])));
    let empty = peer.build(&[], &[]);
    answer(&empty, 42);
    assert_eq!(stat(&empty, "parsed"), 0);
    let shader = peer.write("assets/new.wgsl", "const count=7u;");
    let entry = peer.entry.clone();
    let sources = [(
        &*entry,
        Some(
            &b"import * as shader from \"./assets/new.wgsl\"\nio const answer = shader.count\n"[..],
        ),
    )];
    let added = peer.build(&sources, &[]);
    answer(&added, 7);
    assert_eq!(stat(&added, "parsed"), 1);
    fs::remove_file(&shader).unwrap();
    let removed = peer.build(&[], &[]);
    answer(&removed, 42);
    assert!(removed.metadata.array("assetDependencies").is_empty());
    answer(
        &peer.build(&sources, &[(&shader, Some(b"const count=8u;"))]),
        8,
    );
    let hidden = peer.build(&[], &[(&shader, None)]);
    answer(&hidden, 42);
    assert!(hidden.metadata.array("assetDependencies").is_empty());
    peer.close();
}

#[test]
fn symlink_retargeting_and_duplicate_identity() {
    let mut peer = WirePeer::spawn();
    let first = peer.write("first.json", br#"{"answer":1}"#);
    let second = peer.write("second.json", br#"{"answer":2}"#);
    let link = peer.path("linked.json");
    std::os::unix::fs::symlink(first, &link).unwrap();
    peer.write(
        "main.sq",
        JSON_ANSWER.replace("./data.json", "./linked.json"),
    );
    peer.open(Some(imports([definition(&peer, "linked.json", "json")])));
    answer(&peer.build(&[], &[]), 1);
    fs::remove_file(&link).unwrap();
    std::os::unix::fs::symlink(&second, &link).unwrap();
    let retargeted = peer.build(&[], &[]);
    answer(&retargeted, 2);
    assert_eq!(stat(&retargeted, "parsed"), 1);
    assert_eq!(
        retargeted.metadata.array("assetDependencies")[0].string("path"),
        link
    );
    rejection(
        &peer.build(
            &[],
            &[
                (&link, Some(br#"{"answer":3}"#)),
                (&second, Some(br#"{"answer":4}"#)),
            ],
        ),
        "DuplicateSourcePath",
        "build-project",
    );
    let recovered = peer.build(&[], &[]);
    answer(&recovered, 2);
    assert_eq!(stat(&recovered, "reused"), 1);
    peer.close();
}

#[test]
fn generated_source_collision_leaves_committed_owners_intact() {
    let mut peer = WirePeer::spawn();
    peer.write("data.json", br#"{"answer":42}"#);
    peer.open(Some(imports([definition(&peer, "data.json", "json")])));
    let good = peer.build(&[], &[]);
    answer(&good, 42);
    let path = peer.path("data.json.sq");
    rejection(
        &peer.build(&[(&path, Some(b"const answer=0\n"))], &[]),
        "DuplicateAssetModule",
        "build-project",
    );
    let recovered = peer.build(&[], &[]);
    answer(&recovered, 42);
    assert_eq!(stat(&recovered, "reused"), 1);
    assert_eq!(recovered.payload, good.payload);
    peer.close();
}

#[test]
fn oversized_combined_reply_keeps_revision_and_asset_reuse() {
    let mut peer = WirePeer::spawn();
    let names = ["blob0.bin", "blob1.bin", "blob2.bin", "blob3.bin"];
    for (index, name) in names.iter().enumerate() {
        peer.write(name, [index as u8]);
    }
    peer.open(Some(imports(
        names.map(|name| reference(&peer, name, "application/octet-stream")),
    )));
    let first = peer.build(&[], &[]);
    answer(&first, 42);
    let large = vec![0u8; 16 * 1024 * 1024];
    for name in names {
        peer.write(name, &large);
    }
    rejection(&peer.build(&[], &[]), "response_limit", "build-project");
    for (index, name) in names.iter().enumerate() {
        peer.write(name, [index as u8]);
    }
    let recovered = peer.build(&[], &[]);
    answer(&recovered, 42);
    assert_eq!(stat(&recovered, "reused"), 4);
    assert_eq!(recovered.payload, first.payload);
    peer.close();
}

#[test]
fn positioned_reader_diagnostics() {
    for (kind, bytes, code) in [
        ("json", &b"{"[..], "asset_json"),
        ("json", &[255], "asset_unicode"),
        (
            "catalog",
            br#"{"meshes":["a.mesh.json","a.json"]}"#,
            "asset_catalog",
        ),
        ("text", r#"{"greeting":"😀😀\n"}"#.as_bytes(), "asset_font"),
        (
            "tunables",
            br#"{"tunables":[{"name":"x","default":2,"min":0,"max":1}]}"#,
            "asset_tunables",
        ),
        (
            "wgsl",
            b"struct Parameters { x:u32 }",
            "asset_wgsl_parameters",
        ),
        (
            "wgsl",
            b"const packed=pack2x16float(vec2f(1.0));",
            "asset_wgsl_evaluation",
        ),
    ] {
        let mut peer = WirePeer::spawn();
        let path = peer.path("input");
        peer.open(Some(imports([definition(&peer, "input", kind)])));
        let failed = peer.build(&[], &[(&path, Some(bytes))]);
        let diagnostic = rejection(&failed, code, "asset");
        assert_eq!(diagnostic.string("filename"), path);
        assert!(diagnostic.number("end") <= bytes.len() as u64);
        assert!(!diagnostic.string("message").is_empty());
        if kind == "text" {
            assert_eq!(
                diagnostic.string("message"),
                "text greeting: the font has no 😀\n"
            );
        }
        peer.close();
    }
}

#[test]
fn invalid_native_asset_configurations_terminate_open() {
    let cases = [
        (r#"{"roots":["relative"]}"#, "InvalidNativeAssets"),
        (
            r#"{"imports":[{"module":"relative.sq","path":"/input","kind":"json"}]}"#,
            "InvalidNativeAssets",
        ),
        (
            r#"{"imports":[{"module":"/data.json","path":"/input","kind":"json"}]}"#,
            "InvalidNativeAssets",
        ),
        (
            r#"{"imports":[{"module":"/asset.sq","path":"/input","kind":"reference","type":"Content","export":"content"}]}"#,
            "InvalidNativeAssets",
        ),
        (
            r#"{"imports":[{"module":"/asset.sq","path":"/input","kind":"json","type":"Content"}]}"#,
            "InvalidNativeAssets",
        ),
        (r#"{"roots":[],"unknown":true}"#, "UnknownField"),
    ];
    for (config, error) in cases {
        let mut peer = WirePeer::spawn();
        let request = peer.open_request(Some(json(config)));
        peer.terminal(&request, &[], error);
    }
}

#[test]
fn invalid_asset_partitions_and_operations_terminate_request() {
    for (mode, kind, start, length, deleted, payload, code) in [
        (
            "gap",
            "build",
            1u64,
            1u64,
            false,
            &[255][..],
            "InvalidSources",
        ),
        (
            "deleted bytes",
            "build",
            0,
            1,
            true,
            &[255],
            "InvalidSources",
        ),
        (
            "unused tail",
            "build",
            0,
            0,
            false,
            &[255],
            "InvalidSources",
        ),
        (
            "no native session",
            "build",
            0,
            1,
            false,
            &[255],
            "InvalidRequest",
        ),
        (
            "build options",
            "build",
            0,
            1,
            false,
            &[255],
            "InvalidRequest",
        ),
        ("close assets", "close", 0, 0, false, &[], "InvalidRequest"),
    ] {
        let mut peer = WirePeer::spawn();
        peer.open((mode != "no native session").then(|| json("{}")));
        let mut request = peer.request(kind, 0);
        let mut range = object([
            ("path", peer.path("input").into()),
            ("start", start.into()),
            ("length", length.into()),
        ]);
        if deleted {
            range.put("deleted", JsonValue::Bool(true));
        }
        request.put("assetSources", JsonValue::Array(vec![range]));
        if mode == "build options" {
            request.put("nativeAssets", json("{}"));
        }
        peer.terminal(&request, payload, code);
    }
}

#[test]
fn opt_in_empty_sessions_keep_distinct_reply_schemas() {
    for native in [false, true] {
        let mut peer = WirePeer::spawn();
        peer.open(native.then(|| json(r#"{"imports":[],"roots":[]}"#)));
        let built = peer.build(&[], &[]);
        if native {
            answer(&built, 42);
            assert!(built.metadata.array("assets").is_empty());
            assert!(built.metadata.array("assetDependencies").is_empty());
            assert_eq!(
                built.metadata.field("assetStats"),
                &json(r#"{"parsed":0,"reused":0,"inputBytes":0,"generatedBytes":0}"#)
            );
        } else {
            fields(
                &built.metadata,
                &["kind", "id", "epoch", "revision", "success", "stats"],
            );
            assert_eq!(built.metadata.field("success").as_bool(), Some(true));
            validate_wasm(&built.payload).unwrap();
        }
        peer.close();
    }
}

#[test]
fn duplicate_generated_mappings_reject_recoverably() {
    let mut peer = WirePeer::spawn();
    peer.write("data.json", br#"{"answer":42}"#);
    let mapping = definition(&peer, "data.json", "json");
    peer.open(Some(imports([mapping.clone(), mapping])));
    rejection(
        &peer.build(&[], &[]),
        "DuplicateAssetModule",
        "build-project",
    );
    peer.close();
}

#[test]
fn invalid_reference_media_types_terminate_open() {
    for media in [
        "".into(),
        "text/plain\n".into(),
        "text/plain\r".into(),
        "text/plain\0".into(),
        "a".repeat(257),
        "😀".repeat(129),
    ] {
        let mut peer = WirePeer::spawn();
        let request = peer.open_request(Some(imports([reference(&peer, "input", &media)])));
        peer.terminal(&request, &[], "InvalidNativeAssets");
    }
}

#[test]
fn explicit_aliases_share_input_acquisition_with_root_discovery() {
    let mut peer = WirePeer::spawn();
    let input = r#"{"greeting":"å"}"#;
    let path = peer.write("text.json", input);
    let mut alias = definition(&peer, "text.json", "text");
    alias.put("module", peer.path("alias.sq"));
    let mut config = imports([alias]);
    config.put("roots", JsonValue::Array(vec![peer.path("").into(); 2]));
    peer.open(Some(config));
    let source = r#"import * as normal from "./text.json"
import * as alias from "./alias"
io const answer = do:
  let left = (normal.text).greeting
  let right = (alias.text).greeting
  break if @u32.lt 0 (@array.length left) then if @u32.lt 0 (@array.length right) then @u32.add (@array.get left 0) (@array.get right 0) else 0 else 0
"#;
    let entry = peer.entry.clone();
    let sources = [(&*entry, Some(source.as_bytes()))];
    let built = peer.build(&sources, &[]);
    answer(&built, 458);
    assert_eq!(stat(&built, "parsed"), 2);
    assert_eq!(stat(&built, "inputBytes"), input.len() as u64);
    assert_eq!(
        built.metadata.array("assetDependencies"),
        [object([
            ("path", path.into()),
            ("sha256", sha256(input.as_bytes()).into())
        ])]
    );
    let retained = peer.build(&sources, &[]);
    answer(&retained, 458);
    assert_eq!(stat(&retained, "reused"), 2);
    peer.close();
}

#[test]
fn explicit_mapping_colliding_with_discovered_module_rejects() {
    let mut peer = WirePeer::spawn();
    peer.write("text.json", br#"{"greeting":"a"}"#);
    let mut config = imports([definition(&peer, "text.json", "text")]);
    config.put("roots", JsonValue::Array(vec![peer.path("").into()]));
    peer.open(Some(config));
    rejection(
        &peer.build(&[], &[]),
        "DuplicateAssetModule",
        "build-project",
    );
    peer.close();
}

#[test]
fn long_unicode_json_identifiers_produce_bounded_utf8_and_recover() {
    let mut peer = WirePeer::spawn();
    let path = peer.write("data.json", br#"{"answer":42}"#);
    peer.write("main.sq", JSON_ANSWER);
    peer.open(Some(imports([definition(&peer, "data.json", "json")])));
    let before = peer.build(&[], &[]);
    answer(&before, 42);
    let prefix = "a".repeat(255);
    let input = format!("{{\"{prefix}å\":true}}");
    let failed = peer.build(&[], &[(&path, Some(input.as_bytes()))]);
    let diagnostic = rejection(&failed, "asset_identifier", "asset");
    assert_eq!(diagnostic.string("filename"), path);
    let message = diagnostic.string("message");
    assert_eq!(message, format!("Invalid Squid value/field name: {prefix}"));
    // read_frame verifies UTF-8 before parsing JSON into Rust strings.
    assert!(message.len() <= 1024);
    let start = input.rfind("true").unwrap() as u64;
    assert_eq!(diagnostic.number("start"), start);
    assert_eq!(diagnostic.number("end"), start + 4);
    let recovered = peer.build(&[], &[]);
    answer(&recovered, 42);
    assert_eq!(stat(&recovered, "reused"), 1);
    assert_eq!(recovered.payload, before.payload);
    peer.close();
}
