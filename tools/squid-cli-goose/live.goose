// The compiler owns analysis of overlays, including unsaved dependencies.
import std;
import json;
import binary;
import source;
import project;
import lsp;
import features;

extern fn open_channel(args: Text) -> i64 = "squid_channel";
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
    if available(id,timeout) == 0 { return false; }
    var header: u8[8] = [0;8];
    if read_process(id,header) != 8 { return false; }
    let size = binary::u32le(header,0);
    if size == 0 || size > 16777216 || binary::u32le(header,4) != 0 { return false; }
    meta.resize(size,0);
    return read_process(id,meta) == size;
}

fn stop_live(d: Doc&) {
    if d.live == 0 { return; }
    let _ = wait_process(d.live,2);
    close_process(d.live);
    d.live = 0;
    d.checking = false;
}

fn open_live(server: Session, d: Doc&, path: Text) -> bool {
    d.live = open_channel(str(tool("SQUIDC_BIN","squidc"),"\0serve-project\0"));
    if d.live == 0 { return false; }
    var frame: u8[>..] = [];
    if !read_frame(d.live,frame,2000) { return false; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let hello,_ = json::parse(frame,nodes,decoded);
    if string_field(hello,"protocol") != "squid-project" || int_field(hello,"version") != 1 { return false; }
    let caps = json::member(hello,"capabilities");
    var checks = false;
    d.completes = false;
    if caps {
        var item = caps.first;
        while item {
            let name,_ = json::as_string(item);
            if name == "editor-check-v1" { checks = true; }
            if name == "editor-completion-v1" { d.completes = true; }
            item .= item.next;
        }
    }
    if !checks { return false; }

    var flags: u8[>..] = [];
    for opt in server.options { format(flags,opt,"\0"); }
    project_defaults(flags,path,server.options);
    let args = split(flags,0 as u8);
    var imports: u8[>..] = [];
    var prelude: u8[>..] = [];
    var root: u8[>..] = [];
    for arg,i in args {
        if i+1 == args.len { break; }
        let value = args[i+1];
        if arg == "--std-root" { root.append(value); }
        if arg == "--prelude" {
            if value == "none" { prelude.append("null"); }
            else { prelude.append(quote(value)); }
        }
        if arg == "--alias" {
            let prefix,dir,ok = split_once(value,'=');
            if !ok { return false; }
            comma(imports);
            format(imports,"{\"prefix\":",quote(prefix),",\"root\":",quote(dir),"}");
        }
    }
    let request = str("{\"id\":1,\"kind\":\"open\",\"version\":1,\"entry\":",quote(path),
        ",\"stdRoot\":",quote(root),",\"prelude\":",prelude,",\"imports\":[",imports,"],\"dependencies\":null}");
    var answer: u8[>..] = [];
    if !write_frame(d.live,request,"") || !read_frame(d.live,answer,3000) { return false; }
    var tree: json::Node[>..] = [];
    var strings: u8[>..] = [];
    let opened,_ = json::parse(answer,tree,strings);
    if string_field(opened,"kind") != "open" || int_field(opened,"id") != 1 { return false; }
    d.epoch = save(server.data,string_field(opened,"epoch"));
    d.seq = 1;
    return d.epoch.start < d.epoch.end;
}

fn query(server: Session, d: Doc&, path: Text, pos: i64) -> bool {
    var payload: u8[>..] = [];
    var ranges: u8[>..] = [];
    for doc in server.docs {
        let file = file_path(get(server,doc.uri));
        if file.len == 0 { continue; }
        let text = get(server,doc.text);
        comma(ranges);
        format(ranges,"{\"path\":",quote(file),",\"start\":",payload.len,",\"length\":",text.len,",\"deleted\":false}");
        payload.append(text);
    }
    d.seq++;
    var req = str("{\"id\":",d.seq,",\"epoch\":",quote(get(server,d.epoch)),",\"revision\":0,\"sources\":[",ranges,"],");
    if pos < 0 { req.append("\"kind\":\"check\"}"); }
    else { format(req,"\"kind\":\"complete\",\"snapshot\":",d.seq,",\"filename\":",quote(path),",\"position\":",pos,"}"); }
    return write_frame(d.live,req,payload);
}

fn matches_reply(server: Session, d: Doc, n: json::Node?, kind: Text) -> bool {
    return string_field(n,"kind") == kind && int_field(n,"id") == d.seq &&
           int_field(n,"revision") == 0 && string_field(n,"epoch") == get(server,d.epoch);
}

fn receive_check(server: Session, d: Doc, out: u8[>..]&) -> bool {
    var response: u8[>..] = [];
    if !read_frame(d.live,response,0) { return false; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let n,_ = json::parse(response,nodes,decoded);
    if !matches_reply(server,d,n,"check") { return false; }
    let items = json::member(n,"diagnostics");
    if items {
        var issue = items.first;
        while issue {
            format(out,"{\"kind\":\"diagnostic\",\"filename\":",quote(string_field(issue,"filename")),",\"code\":",
                   quote(string_field(issue,"code")),",\"start\":",int_field(issue,"start"),",\"end\":",int_field(issue,"end"),
                   ",\"message\":",quote(string_field(issue,"message")),"}\n");
            issue .= issue.next;
        }
    }
    return true;
}

fn complete(server: Session, d: Doc&, pos: i64, out: u8[>..]&) -> bool {
    let path = file_path(get(server,d.uri));
    let s = get(server,d.text);
    var response: u8[>..] = [];
    if !query(server,d,path,pos) || !read_frame(d.live,response,5000) { return false; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let reply,_ = json::parse(response,nodes,decoded);
    if !matches_reply(server,d,reply,"complete") || int_field(reply,"snapshot") != d.seq ||
       string_field(reply,"filename") != path[..] || int_field(reply,"position") != pos { return false; }
    let items = json::member(reply,"items");
    let replace = json::member(reply,"replace");
    let range = span(s,int_field(replace,"start"),int_field(replace,"end"));
    if items {
        var item = items.first;
        while item {
            let name = string_field(item,"label");
            let text = string_field(item,"insertText");
            comma(out);
            format(out,"{\"label\":",quote(name),",\"detail\":",quote(string_field(item,"detail")),
                ",\"textEdit\":{\"range\":",range,",\"newText\":",quote(if text.len > 0 { text } else { name }),"}}");
            item .= item.next;
        }
    }
    return true;
}
