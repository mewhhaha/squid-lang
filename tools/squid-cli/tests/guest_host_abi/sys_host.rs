use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::Arc;
use std::thread;

use squid_cli::sys_host::{HostHttpResponse, SysHost};
use squid_cli::test_harness::AbiValue::U32;
use squid_cli::test_harness::TempProject;

use crate::helpers::guest;

#[test]
fn ssys1_end_to_end_guest_to_host_capabilities() {
    let temp = TempProject::new().unwrap();
    let sandbox_root = temp.path().join("sandbox");
    std::fs::create_dir_all(&sandbox_root).unwrap();

    // Start a real localhost TCP echo server for the Net.tcp_* capability round-trip.
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let tcp_port = listener.local_addr().unwrap().port() as u32;
    let server_thread = thread::spawn(move || {
        if let Ok((mut stream, _)) = listener.accept() {
            let mut buf = [0u8; 64];
            if let Ok(n) = stream.read(&mut buf) {
                let mut reply = b"ECHO:".to_vec();
                reply.extend_from_slice(&buf[..n]);
                let _ = stream.write_all(&reply);
            }
        }
    });

    let source = format!(
        r#"
import * as env from "std/env"
import * as fs from "std/fs"
import * as io from "std/io"
import * as net from "std/net"
import * as rand from "std/rand"
import * as string from "std/string"
import * as sys_wire from "std/sys_wire"
import * as time from "std/time"

io run_all (host: #[U32] -> #[U32] ! {{Foreign}}): U32 ! {{Foreign}} =>
  return use sys_wire.with_host host (func () =>
    return use io.with_sys (func () =>
      return use fs.with_sys (func () =>
        return use time.with_sys (func () =>
          return use env.with_sys (func () =>
            return use net.with_sys (func () =>
              return use rand.with_sys (func () =>
                let score: U32 = 0

                // 1. Stdio: stdin read + stdout/stderr writes
                use stdin_res <- io.read_all_stdin ()
                if let $Ok raw = stdin_res:
                  if let $Just s = String.from_bytes raw:
                    if s == "ping-stdin":
                      score := self + 1
                use _ <- io.println "hello-stdout"
                use _ <- io.eprintln "hello-stderr"

                // 2. Fs: mkdir, write, append, read, metadata, traversal blocked!
                use _ <- fs.Fs.mkdir "/sub"
                use _ <- fs.write_string "/sub/note.txt" "squid"
                use _ <- fs.append_string "/sub/note.txt" "-ssys1"
                use read_res <- fs.read_string "/sub/note.txt"
                if let $Ok txt = read_res:
                  if txt == "squid-ssys1":
                    score := self + 1
                use esc_res <- fs.Fs.read_file "/../Cargo.toml"
                if let $Err err = esc_res:
                  if err == $fs.PermissionDenied:
                    score := self + 1

                // 3. Clock: real unix nanos > 2020 and monotonic advances across sleep
                use unix_ns <- time.Clock.now_unix_nanos ()
                if unix_ns > 1_577_836_800_000_000_000i64:
                  score := self + 1
                use m0 <- time.Clock.monotonic_nanos ()
                use _ <- time.Clock.sleep_nanos 1_000_000u64
                use m1 <- time.Clock.monotonic_nanos ()
                if m1 > m0:
                  score := self + 1

                // 4. Env: args, get_var, set_var, current_dir, set_exit_code
                use argv <- env.Env.args ()
                if argv.length == 2:
                  score := self + 1
                use mode <- env.Env.get_var "SQUID_ENV"
                if let $Just mval = mode:
                  if mval == "test":
                    score := self + 1
                use _ <- env.Env.set_var ("FROM_GUEST", "ok")
                use cwd <- env.Env.current_dir ()
                if let $Ok cdir = cwd:
                  if cdir == "/sandbox":
                    score := self + 1
                use _ <- env.Env.set_exit_code 42i32

                // 5. OS Entropy: 16 bytes returned, non-all-zero
                use ent <- rand.Entropy.fill_bytes 16
                let any_nonzero = false
                for i in 0..ent.length:
                  if ent[i] != 0u8:
                    any_nonzero := true
                if ent.length == 16 and any_nonzero:
                  score := self + 1

                // 6. Net: real localhost TCP round-trip + HTTP handler + allowlist block
                use tcp_ok <- net.Net.tcp_connect (net.addr "127.0.0.1" {tcp_port})
                if let $Ok h = tcp_ok:
                  use _ <- net.Net.tcp_write (h, @copy b"hi")
                  use r <- net.Net.tcp_read (h, 32)
                  if let $Ok msg = r:
                    if let $Just s = String.from_bytes msg:
                      if s == "ECHO:hi":
                        score := self + 1
                  use _ <- net.Net.tcp_close h
                use denied <- net.Net.tcp_connect (net.addr "93.184.216.34" 80)
                if let $Err nerr = denied:
                  if nerr == $net.ConnectionRefused:
                    score := self + 1
                use hresp <- net.http_get "https://api.local/ping"
                if let $Ok resp = hresp:
                  if resp.status == 200:
                    if let $Just body_str = resp.body_string:
                      if body_str == "pong":
                        score := self + 1

                return score)))))))
"#
    );

    let mut vars = BTreeMap::new();
    vars.insert("SQUID_ENV".to_string(), "test".to_string());

    let host = Arc::new(
        SysHost::deny_all()
            .with_stdio(b"ping-stdin".to_vec())
            .with_fs_root(sandbox_root.clone())
            .with_real_clock()
            .with_env(
                vec!["app".into(), "--run".into()],
                vars,
                "/sandbox".into(),
            )
            .with_os_entropy()
            .with_tcp_allowlist(vec!["127.0.0.1".into()])
            .with_http_handler(|req| {
                if req.url == "https://api.local/ping" {
                    Ok(HostHttpResponse {
                        status: 200,
                        headers: vec![("content-type".into(), "text/plain".into())],
                        body: b"pong".to_vec(),
                    })
                } else {
                    Ok(HostHttpResponse {
                        status: 404,
                        headers: Vec::new(),
                        body: Vec::new(),
                    })
                }
            }),
    );

    let mut instance = guest(&source);
    let result = instance
        .call_with_callback("run_all", host.callback())
        .unwrap();
    let _ = server_thread.join();

    // All 12 capability checks passed inside real wtime ABI-8 execution!
    assert_eq!(result, U32(12));
    assert_eq!(host.stdout_bytes(), b"hello-stdout\n");
    assert_eq!(host.stderr_bytes(), b"hello-stderr\n");
    assert_eq!(host.exit_code(), 42);
    assert_eq!(
        host.env_vars().get("FROM_GUEST").map(String::as_str),
        Some("ok")
    );
    assert_eq!(
        std::fs::read_to_string(sandbox_root.join("sub/note.txt")).unwrap(),
        "squid-ssys1"
    );
}

#[test]
fn ssys1_deny_all_has_zero_ambient_authority() {
    let source = r#"
import * as fs from "std/fs"
import * as io from "std/io"
import * as sys_wire from "std/sys_wire"

io check_denied (host: #[U32] -> #[U32] ! {Foreign}): U32 ! {Foreign} =>
  return use sys_wire.with_host host (func () =>
    return use io.with_sys (func () =>
      return use fs.with_sys (func () =>
        let denied: U32 = 0
        use r1 <- io.Stdio.write_stdout (@copy b"x")
        if let $Err e1 = r1:
          if e1 == $io.PermissionDenied:
            denied := self + 1
        use r2 <- fs.Fs.read_file "/etc/passwd"
        if let $Err e2 = r2:
          if e2 == $fs.PermissionDenied:
            denied := self + 1
        return denied)))
"#;

    let host = Arc::new(SysHost::deny_all());
    let mut instance = guest(source);
    let result = instance
        .call_with_callback("check_denied", host.callback())
        .unwrap();
    assert_eq!(result, U32(2));
}

#[test]
fn ssys1_host_crypto_capability_roundtrip_and_deny_all() {
    let source = r#"
import * as crypto from "std/crypto"
import * as enc from "std/encoding"
import * as sys_wire from "std/sys_wire"

io run_crypto (host: #[U32] -> #[U32] ! {Foreign}): U32 ! {Foreign} =>
  return use crypto.with_host host (func () =>
    let score: U32 = 0
    use sha <- crypto.Crypto.sha256 (@copy b"abc")
    if enc.hex_encode (&sha[..]) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad":
      score := self + 1
    use mac <- crypto.Crypto.hmac_sha256 (@copy b"Jefe", @copy b"what do ya want for nothing?")
    if enc.hex_encode (&mac[..]) == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843":
      score := self + 1
    use b3 <- crypto.Crypto.blake3 (@copy b"abc")
    if enc.hex_encode (&b3[..]) == "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85":
      score := self + 1
    let ikm: #[U8] = @array.fill 22 0x0bu8
    let salt: #[U8] = @array.generate 13 (func i => i.to_u8)
    let info: #[U8] = @array.generate 10 (func i => (0xf0u32 + i).to_u8)
    use okm_opt <- crypto.Crypto.hkdf_sha256 (salt, ikm, info, 42)
    if let $Just okm = okm_opt:
      if enc.hex_encode (&okm[..]) == "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865":
        score := self + 1
    use eq1 <- crypto.Crypto.ct_eq (@copy b"secret", @copy b"secret")
    use eq2 <- crypto.Crypto.ct_eq (@copy b"secret", @copy b"secrex")
    if eq1 and not eq2:
      score := self + 1
    use rnd <- crypto.Crypto.random_bytes 32
    let any_nz = false
    for i in 0..rnd.length:
      if rnd[i] != 0u8:
        any_nz := true
    if rnd.length == 32 and any_nz:
      score := self + 1
    return score)
"#;

    let granted = Arc::new(SysHost::deny_all().with_crypto());
    let mut instance = guest(source);
    let result = instance
        .call_with_callback("run_crypto", granted.callback())
        .unwrap();
    assert_eq!(result, U32(6));

    // Without .with_crypto(), every op is denied (returns empty/false/Nothing -> score 0).
    let denied = Arc::new(SysHost::deny_all());
    let mut denied_instance = guest(source);
    let denied_result = denied_instance
        .call_with_callback("run_crypto", denied.callback())
        .unwrap();
    assert_eq!(denied_result, U32(0));
}

#[test]
fn crypto_barrier_and_zeroize_emit_opaque_wasm_and_enforce_linearity() {
    use squid_cli::test_harness::{BuildOptions, CompilerMode, compile_source_with};

    // 1. Verify emitted Wasm contains the Page-0[776] opaque loads, memory.fill (0xfc 0x0b),
    //    and Page-0[784] observable wipe sink, and executes cleanly.
    let source = r#"
import * as crypto from "std/crypto"

io check_crypto (input: #[U8]): U32 =>
  let copy_buf = @copy input
  let same = crypto.constant_time_eq (&input[..]) (&copy_buf[..])
  let choice: U32 = if same then 1 else 0
  let picked = crypto.ct_select_u64 choice 1u64 0u64
  crypto.zeroize_bytes copy_buf
  return picked.to_u32

io leak_canary (): U32 =>
  let buf: #[U8] = Array.with_capacity 64
  for i in 0..24:
    buf := self.push (0xa0u8 + i.to_u8)
  return buf.length

io wipe_canary (): U32 =>
  let buf: #[U8] = Array.with_capacity 64
  for i in 0..24:
    buf := self.push (0xa0u8 + i.to_u8)
  let len = buf.length
  @crypto.zeroize buf
  return len
"#;
    let built = compile_source_with(source, &BuildOptions::default(), CompilerMode::Cli).unwrap();
    built.assert_ok();
    let wasm = built.wasm();

    // Check Wasm bytecode contains:
    // - i32.load8_u align=0 offset=776 (0x2d 0x00 0x88 0x06)
    // - i32.load align=2 offset=776    (0x28 0x02 0x88 0x06)
    // - i64.load align=3 offset=776    (0x29 0x03 0x88 0x06)
    // - memory.fill mem=0              (0xfc 0x0b 0x00)
    // - i32.store8 align=0 offset=784  (0x3a 0x00 0x90 0x06)
    let has_seq = |needle: &[u8]| wasm.windows(needle.len()).any(|w| w == needle);
    assert!(has_seq(&[0x2d, 0x00, 0x88, 0x06]), "missing i32.load8_u offset=776 crypto barrier");
    assert!(has_seq(&[0x28, 0x02, 0x88, 0x06]), "missing i32.load offset=776 crypto barrier");
    assert!(has_seq(&[0x29, 0x03, 0x88, 0x06]), "missing i64.load offset=776 crypto barrier");
    assert!(has_seq(&[0xfc, 0x0b, 0x00]), "missing memory.fill in @crypto.zeroize");
    assert!(has_seq(&[0x3a, 0x00, 0x90, 0x06]), "missing i32.store8 offset=784 wipe sink");

    let mut inst = squid_cli::test_harness::GuestInstance::new(wasm).unwrap();
    let out = inst
        .call(
            "check_crypto",
            squid_cli::test_harness::AbiValue::Array(
                b"secret-key-bytes"
                    .iter()
                    .map(|&b| squid_cli::test_harness::AbiValue::U8(b))
                    .collect(),
            ),
        )
        .unwrap();
    assert_eq!(out, U32(1));

    // Read all linear memory pages from a GuestInstance.
    let dump_linear_memory = |g: &squid_cli::test_harness::GuestInstance| -> Vec<u8> {
        let mem = match g.runtime.instance.export(&g.runtime.store, "squid:memory") {
            Ok(wtime_runtime::External::Memory(m)) => m,
            other => panic!("expected squid:memory export, got {other:?}"),
        };
        let mut all = Vec::new();
        let mut off = 0u64;
        while let Ok(page) = g.runtime.store.read_memory(mem, off, 65536) {
            all.extend_from_slice(&page);
            off += 65536;
        }
        assert!(!all.is_empty(), "linear memory dump must be non-empty");
        all
    };
    // Inspect bytes [8..24] (past any allocator free-list next pointer written at offset 0 on free).
    let canary_tail: Vec<u8> = (8u8..24u8).map(|i| 0xa0u8 + i).collect();

    // Control: without @crypto.zeroize, normal heap deallocation leaves secret bytes in linear memory.
    let mut leak_inst = squid_cli::test_harness::GuestInstance::new(wasm).unwrap();
    assert_eq!(
        leak_inst
            .call("leak_canary", squid_cli::test_harness::AbiValue::Unit)
            .unwrap(),
        U32(24)
    );
    let leak_mem = dump_linear_memory(&leak_inst);
    assert!(
        leak_mem
            .windows(canary_tail.len())
            .any(|w| w == canary_tail.as_slice()),
        "control leak_canary should leave freed canary tail bytes in linear memory"
    );

    // Zeroized: @crypto.zeroize physically scrubs the buffer out of linear memory before free.
    let mut wipe_inst = squid_cli::test_harness::GuestInstance::new(wasm).unwrap();
    assert_eq!(
        wipe_inst
            .call("wipe_canary", squid_cli::test_harness::AbiValue::Unit)
            .unwrap(),
        U32(24)
    );
    let wipe_mem = dump_linear_memory(&wipe_inst);
    assert!(
        !wipe_mem
            .windows(canary_tail.len())
            .any(|w| w == canary_tail.as_slice()),
        "@crypto.zeroize must erase secret canary bytes from linear memory"
    );
    assert_eq!(
        &wipe_mem[776..784],
        &[0u8; 8],
        "Page-0[776..784] crypto barrier slot must remain zero"
    );

    // 2. Verify using a buffer AFTER @crypto.zeroize is rejected at compile time (spent_value).
    let use_after_zeroize = r#"
io bad (): U32 =>
  let buf: #[U8] = #[1u8, 2, 3]
  @crypto.zeroize buf
  return buf.length
"#;
    let rejected_spent =
        compile_source_with(use_after_zeroize, &BuildOptions::default(), CompilerMode::Cli)
            .unwrap();
    assert!(!rejected_spent.ok, "use after @crypto.zeroize must fail");
    assert!(
        rejected_spent
            .diagnostics
            .iter()
            .any(|d| d.code == "spent_value"),
        "expected spent_value, got: {:?}",
        rejected_spent.diagnostics
    );

    // 3. Verify passing a borrowed array parameter to @crypto.zeroize is rejected (own_argument).
    let borrow_zeroize = r#"
func wipe_borrowed (buf: #[U8]): Unit =>
  @crypto.zeroize buf
  return ()
io bad (): U32 =>
  let buf: #[U8] = #[1u8, 2, 3]
  wipe_borrowed buf
  return buf.length
"#;
    let rejected_own =
        compile_source_with(borrow_zeroize, &BuildOptions::default(), CompilerMode::Cli).unwrap();
    assert!(!rejected_own.ok, "@crypto.zeroize on borrowed param must fail");
    assert!(
        rejected_own
            .diagnostics
            .iter()
            .any(|d| d.code == "own_argument"),
        "expected own_argument, got: {:?}",
        rejected_own.diagnostics
    );
}

