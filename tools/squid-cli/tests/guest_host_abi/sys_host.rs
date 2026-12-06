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
