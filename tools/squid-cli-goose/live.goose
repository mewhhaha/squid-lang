import wire;
// The compiler owns analysis of overlays, including unsaved dependencies.
import std;
import json;
import binary;
import source;
import project;
import lsp;
import features;

fn stop_live(d: Doc&) {
    if d.live == 0 { return; }
    let _ = wait_process(d.live,2);
    close_process(d.live);
    d.live = 0;
    d.checking = false;
}

fn open_live(server: Session, d: Doc&, path: Text) -> bool {
    var cmd = str(tool("SQUIDC_BIN","squidc"),"\0serve-project\0");
    project_defaults(cmd,path,server.options,"serve-project");
    d.live = open_channel(cmd);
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

    let request = open_request(path,server.options);
    if request.len == 0 { return false; }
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

fn complete(server: Session, d: Doc&, pos: i64, out: u8[>..]&, probe: Text = "") -> bool {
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
            if probe.len > 0 {
                if name == probe { out.append(string_field(item,"detail")); return true; }
                item .= item.next;
                continue;
            }
            let text = string_field(item,"insertText");
            comma(out);
            format(out,"{\"label\":",quote(name),",\"detail\":",quote(string_field(item,"detail")),
                ",\"textEdit\":{\"range\":",range,",\"newText\":",quote(if text.len > 0 { text } else { name }),"}}");
            item .= item.next;
        }
    }
    return true;
}

// Ask for an expression's type through the same revision-checked completion
// channel. Never displace a pending diagnostics request or query stale text.
fn live_type(server: Session, uri: Text, word: Word) -> u8[>..] {
    var ty: u8[>..] = [];
    for current,i in server.docs {
        if get(server,current.uri) != uri || current.live == 0 || !current.completes || current.due != 0 { continue; }
        var doc = current;
        if !complete(server,doc,word.end,ty,word.text) { stop_live(doc); }
        server.docs[i] = doc;
        break;
    }
    return ty;
}
