// The portable wtime cdylib callback takes one scalar payload. For the
// runner's private module only, lower trace(ptr, count) to a single i64.
// Keep all existing function indices, including worker table slots.
import std;
import source;
import runtime;
import wasi_io;
import wasi_link;

fn link_aot_trace(wasm: Text, out: Code&) -> bool {
    var types: Text[>..] = [];
    var imported = 0;
    var trace = -1;
    var signature = -1;
    var defined = -1;
    var wrapped = false;
    var r = Cursor {data:wasm,pos:8,..};
    out.append(wasm[..8]);
    while r.ok && r.pos < wasm.len {
        let start = r.pos;
        let kind = byte(r);
        let payload = string(r);
        if !r.ok { return false; }
        var p = Cursor {data:payload,..};
        var data: Code = [];
        if kind == 1 {
            let n = count(p);
            uleb(data,n+1);
            data.append(payload[p.pos..]);
            data.append("\x60\x01\x7e\0"); // (i64) -> ()
            for i in n {
                let from = p.pos;
                if byte(p) != 0x60 { return false; }
                let _ = string(p); let _ = string(p);
                if !p.ok { return false; }
                types.push(payload[from..p.pos]);
            }
        } else if kind == 2 {
            imported = count(p);
            uleb(data,imported);
            for i in imported {
                let from = p.pos;
                let module = string(p);
                let name = string(p);
                if byte(p) != 0 { return false; }
                let sig = leb(p);
                if !p.ok || sig >= types.len { return false; }
                if module == "squid:debug" && name == "trace" {
                    if trace >= 0 || types[sig] != "\x60\x02\x7f\x7f\0" { return false; }
                    trace = i;
                    signature = sig;
                    blob(data,module); blob(data,"trace_packed"); data.push(0); uleb(data,types.len);
                } else { data.append(payload[from..p.pos]); }
            }
        } else if kind == 3 && trace >= 0 {
            defined = count(p);
            uleb(data,defined+1);
            data.append(payload[p.pos..]);
            uleb(data,signature);
            for i in defined { let _ = leb(p); }
        } else if kind == 10 && trace >= 0 {
            if count(p) != defined { return false; }
            uleb(data,defined+1);
            for i in defined {
                let body = string(p);
                var refs: Fix[>..] = [];
                if !p.ok || !scan_body(body,refs,-1,-1) { return false; }
                var patched: Code = [];
                var from = 0;
                for ref in refs {
                    if ref.kind != RefKind.Function || ref.index != trace { continue; }
                    patched.append(body[from..ref.start]);
                    uleb(patched,imported+defined);
                    from = ref.end;
                }
                if from == 0 { blob(data,body); }
                else { patched.append(body[from..]); blob(data,patched); }
            }
            // (u64(count) << 32) | u64(ptr)
            var adapter: Code = [];
            adapter.push(0); // no local declarations
            local(adapter,0); adapter.push(0xad); // i64.extend_i32_u
            local(adapter,1); adapter.push(0xad);
            adapter.append("\x42\x20\x86\x84"); // i64.const 32, shl, or
            invoke(adapter,trace); end_block(adapter);
            blob(data,adapter);
            wrapped = true;
        } else {
            out.append(wasm[start..r.pos]);
            continue;
        }
        if !done(p) { return false; }
        emit_section(out,kind,data);
    }
    // An optimizer can eliminate the last trace, leaving only its metadata.
    if trace < 0 { out.resize(0); }
    return done(r) && (trace < 0 || wrapped);
}
