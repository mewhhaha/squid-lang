// Compiler project protocol shared by interactive and generated sources.
import std;
import json;
import binary;
import source;
import project;

extern fn open_channel(args: Text, capture: i64 = 0) -> i64 = "squid_channel";
extern fn transmit(id: i64, data: Text) -> i64 = "squid_send";
extern fn available(id: i64, timeout: i64) -> i64 = "squid_available";

fn write_frame(id: i64, meta: Text, data: Text) -> bool {
    if meta.len > 16777216 || meta.len+data.len+8 > 67108864 { return false; }
    var buf: u8[>..] = [];
    binary::write_u32le(buf,meta.len as u32);
    binary::write_u32le(buf,data.len as u32);
    buf.append(meta);
    buf.append(data);
    return transmit(id,buf) != 0;
}

fn read_frame(id: i64, meta: u8[>..]&, timeout: i64) -> bool {
    var data: u8[>..] = [];
    return read_frame_data(id,meta,data,timeout) && data.len == 0;
}

fn read_frame_data(id: i64, meta: u8[>..]&, data: u8[>..]&, timeout: i64) -> bool {
    if available(id,timeout) == 0 { return false; }
    var header: u8[8] = [0;8];
    if read_process(id,header) != 8 { return false; }
    let size = binary::u32le(header,0);
    let n = binary::u32le(header,4) as i64;
    if size == 0 || size > 16777216 || n+size+8 > 67108864 { return false; }
    meta.resize(size,0);
    if read_process(id,meta) != size { return false; }
    if n == 0 { return true; }
    data.resize(n,0);
    return read_process(id,data) == n;
}

fn open_request(path: Text, options: u8[:][:]) -> u8[>..] {
    var flags: u8[>..] = [];
    for opt in options { format(flags,opt,"\0"); }
    project_defaults(flags,path,options);
    let args = split(flags,0 as u8);
    var dependencies = str("null");
    var imports: u8[>..] = [];
    var prelude: u8[>..] = [];
    var root: u8[>..] = [];
    for arg,i in args {
        if i+1 == args.len { break; }
        let value = args[i+1];
        if arg == "--dependencies" { dependencies = quote(absolute(value)); }
        if arg == "--std-root" { root.append(absolute(value)); }
        if arg == "--prelude" {
            if value == "none" { prelude.append("null"); }
            else { prelude.append(quote(absolute(value))); }
        }
        if arg == "--alias" {
            let prefix,dir,ok = split_once(value,'=');
            if !ok { return str(""); }
            if imports.len > 0 { imports.push(','); }
            format(imports,"{\"prefix\":",quote(prefix),",\"root\":",quote(absolute(dir)),"}");
        }
    }
    return str("{\"id\":1,\"kind\":\"open\",\"version\":1,\"entry\":",quote(path),
        ",\"stdRoot\":",quote(root),",\"prelude\":",prelude,",\"imports\":[",imports,"],\"dependencies\":",dependencies,"}");
}
