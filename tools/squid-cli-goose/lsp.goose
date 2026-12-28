import insight;
import navigation;
import version;
import wire;
import std;
import os;
import json;
import source;
import project;
import features;
import live;

extern fn prepare_stdio() = "squid_stdio";
extern fn input_ready(ms: i64) -> i64 = "squid_ready";

fn frame(out: u8[>..]&) -> bool {
    var length = -1;
    loop {
        var line: u8[>..] = [];
        if !read_line(line) { return false; }
        if line.len == 0 { break; }
        if starts_with(line,"Content-Length:") {
            let n,valid = parse_int(trim(line[15..]));
            if !valid || n < 1 || n > 33554432 { return false; }
            length = n;
        }
    }
    return length > 0 && read_stdin(out,length) && out.len == length;
}

fn send(body: Text) {
    write_stdout(str("Content-Length: ",body.len,"\r\n\r\n"));
    write_stdout(body);
    flush_stdout();
}

fn reply(id: Text, result: Text) {
    if id.len > 0 { send(str("{\"jsonrpc\":\"2.0\",\"id\":",id,",\"result\":",result,"}")); }
}

fn reject(id: Text, code: i64, msg: Text) {
    if id.len > 0 { send(str("{\"jsonrpc\":\"2.0\",\"id\":",id,",\"error\":{\"code\":",code,",\"message\":",quote(msg),"}}")); }
}

fn request_id(obj: json::Node?) -> u8[>..] {
    let n = json::member(obj,"id");
    let num,ok = json::as_i64(n);
    if ok { return str(num); }
    let text,is_text = json::as_string(n);
    if is_text { return quote(text); }
    return str("");
}

fn file_path(uri: Text) -> u8[>..] {
    var path: u8[>..] = [];
    if !starts_with(uri,"file://") { return path; }
    var i = 7;
    if uri.len > 9 && uri[7] == '/' && uri[9] == ':' { i++; }
    while i < uri.len {
        if uri[i] == '%' && i+2 < uri.len {
            let v,ok = parse_uint(uri[i+1..i+3],16);
            if !ok || v == 0 { return str(""); }
            path.push(v as u8);
            i += 3;
        } else {
            path.push(uri[i]);
            i++;
        }
    }
    return path;
}

struct Stored { start: i64 = 0, end: i64 = 0 }
struct Doc {
    uri: Stored = Stored {..},
    text: Stored = Stored {..},
    version: i64 = 0,
    due: i64 = 0,
    live: i64 = 0,
    epoch: Stored = Stored {..},
    seq: i64 = 0,
    checking: bool = false,
    completes: bool = false,
    child: i64 = 0,
    tmp: Stored = Stored {..},
    items: Stored = Stored {..},
}
struct Pull { id: Stored, uri: Stored }
struct Session {
    docs: Doc[>..<]&,
    pulls: Pull[>..<]&,
    data: u8[>..]&,
    options: u8[:][:],
    root: u8[>..]&,
}

fn save(buf: u8[>..]&, text: Text) -> Stored {
    let pos = buf.len;
    buf.append(text);
    return Stored {pos,buf.len};
}

fn get(server: Session, value: Stored) -> Text {
    return server.data[value.start..value.end];
}

// Retain only the current open buffers and outstanding requests.
fn compact(server: Session) {
    var fresh: u8[>..] = [];
    for i in server.docs.len {
        let d = server.docs[i];
        server.docs[i].uri = save(fresh,get(server,d.uri));
        server.docs[i].text = save(fresh,get(server,d.text));
        server.docs[i].epoch = save(fresh,get(server,d.epoch));
        server.docs[i].tmp = save(fresh,get(server,d.tmp));
        server.docs[i].items = save(fresh,get(server,d.items));
    }
    for i in server.pulls.len {
        let p = server.pulls[i];
        server.pulls[i] = Pull {save(fresh,get(server,p.id)),save(fresh,get(server,p.uri))};
    }
    replace_data(server.data,fresh);
}

fn replace_data(data: u8[>..]&, fresh: Text) {
    data.resize(0);
    data.append(fresh);
}

fn publish(server: Session, d: Doc) {
    send(str("{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":",
        quote(get(server,d.uri)),",\"version\":",d.version,",\"diagnostics\":",get(server,d.items),"}}"));
}

fn report(id: Text, items: Text) {
    reply(id,str("{\"kind\":\"full\",\"items\":",items,"}"));
}

fn finish_pulls(server: Session, uri: Text, id: Text, items: Text) {
    var keep = 0;
    for p in server.pulls {
        if (uri.len == 0 || get(server,p.uri) == uri) && (id.len == 0 || get(server,p.id) == id) {
            if items.len == 0 { reject(get(server,p.id),-32800,"Request cancelled"); }
            else { report(get(server,p.id),items); }
        } else { server.pulls[keep] = p; keep++; }
    }
    server.pulls.resize(keep);
}

fn cancel(server: Session, d: Doc&, close: bool = true) {
    if close || d.checking { stop_live(d); }
    if d.child != 0 {
        let _ = wait_process(d.child,2);
        close_process(d.child);
        d.child = 0;
    }
    if get(server,d.tmp).len > 0 { let _ = delete_file(get(server,d.tmp)); d.tmp = Stored {..}; }
    d.due = 0;
}

fn check_buffers(server: Session) {
    for i in server.docs.len {
        var d = server.docs[i];
        if d.due == 0 || d.due > clock_ns() { continue; }
        let path = file_path(get(server,d.uri));
        var output: u8[>..] = [];
        var checked = false;
        if d.child == 0 && path.len > 0 {
            if d.live == 0 {
                // Bound the number of resident compiler sessions for large workspaces.
                var active = 0;
                var idle = -1;
                for other,j in server.docs {
                    if other.live == 0 { continue; }
                    active++;
                    if !other.checking { idle = j; }
                }
                if active >= 4 {
                    if idle < 0 { continue; }
                    stop_live(server.docs[idle]);
                }
                if !open_live(server,d,path) { stop_live(d); }
            }
            if d.live != 0 && !d.checking {
                d.checking = query(server,d,path,-1);
                if !d.checking { stop_live(d); }
            }
            if d.checking {
                if available(d.live,0) == 0 { server.docs[i] = d; continue; }
                checked = receive_check(server,d,output);
                d.checking = false;
                if !checked { stop_live(d); }
            }
        }
        if !checked && d.child == 0 && path.len > 0 {
            let tmp = str(parent(path),"/.squid-lsp-",random_seed(),".sq-tmp");
            if write_file_atomic(tmp,get(server,d.text)) {
                d.tmp = save(server.data,tmp);
                d.child = compile_project("check-project",get(server,d.tmp),"",server.options);
                server.docs[i] = d;
            }
            if d.child == 0 { write_stderr("Could not check the open document with squidc. Check SQUIDC_BIN.\n"); }
        }
        if d.child != 0 {
            if wait_process(d.child,0) < 0 { continue; }
            collect(d.child,output);
            d.child = 0;
        }
        let target = if checked { path[..] } else { get(server,d.tmp) };
        let items = diagnostics(server,get(server,d.text),output,target,get(server,d.uri));
        cancel(server,d,false);
        d.items = save(server.data,items);
        server.docs[i] = d;
        publish(server,d);
        finish_pulls(server,get(server,d.uri),"",get(server,d.items));
    }
}

let init_result = "{\"capabilities\":{\"positionEncoding\":\"utf-16\",\"textDocumentSync\":{\"openClose\":true,\"change\":1,\"save\":true},\"renameProvider\":{\"prepareProvider\":true},\"documentFormattingProvider\":true,\"documentSymbolProvider\":true,\"workspaceSymbolProvider\":true,\"hoverProvider\":true,\"typeDefinitionProvider\":true,\"implementationProvider\":true,\"inlayHintProvider\":true,\"codeLensProvider\":{\"resolveProvider\":false},\"signatureHelpProvider\":{\"triggerCharacters\":[\" \",\"(\"],\"retriggerCharacters\":[\" \"]},\"completionProvider\":{\"resolveProvider\":false,\"triggerCharacters\":[\".\",\"$\",\"@\",\":\",\"\\\"\",\"/\"]},\"codeActionProvider\":{\"codeActionKinds\":[\"quickfix\",\"refactor.rewrite\",\"refactor.extract\",\"source.organizeImports\",\"source.fixAll\"]},\"definitionProvider\":true,\"referencesProvider\":true,\"documentHighlightProvider\":true,\"foldingRangeProvider\":true,\"diagnosticProvider\":{\"interFileDependencies\":true,\"workspaceDiagnostics\":false},\"semanticTokensProvider\":{\"legend\":{\"tokenTypes\":[\"namespace\",\"type\",\"typeParameter\",\"parameter\",\"variable\",\"property\",\"enumMember\",\"function\",\"method\",\"keyword\",\"modifier\",\"comment\",\"string\",\"number\",\"operator\",\"macro\",\"label\"],\"tokenModifiers\":[\"declaration\",\"readonly\",\"modification\",\"defaultLibrary\"]},\"full\":true}}}";

fn dispatch(server: Session, body: Text, shutdown: bool&) -> bool {
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let request,err = json::parse(body,nodes,decoded);
    if err.len > 0 { reject("null",-32700,"Parse error"); return true; }
    let id = request_id(request);
    let method = string_field(request,"method");
    let params = json::member(request,"params");
    if method == "exit" { return false; }
    if shutdown { reject(id,-32600,"Server shut down"); return true; }
    if method == "initialize" {
        server.root.append(file_path(string_field(params,"rootUri")));
        reply(id,str(init_result[..init_result.len-1],",\"serverInfo\":{\"name\":\"squid\",\"version\":",quote(cli_version),"}}"));
        return true;
    }
    if method == "shutdown" {
        for i in server.docs.len { cancel(server,server.docs[i]); }
        finish_pulls(server,"","","");
        shutdown = true;
        reply(id,"null");
        return true;
    }
    if method == "$/cancelRequest" {
        let key = request_id(params);
        if key.len > 0 { finish_pulls(server,"",key,""); }
        return true;
    }
    if method == "workspace/symbol" {
        var query = str(string_field(params,"query"));
        to_lower(query);
        var matches = str("[");
        var uris: Text[>..] = [];
        var names: u8[>..] = [];
        workspace(server,names,uris);
        for path in uris {
            var data: u8[>..] = [];
            if read_source(server,path,data) { open_symbols(matches,path,data,query); }
        }
        matches.push(']');
        reply(id,matches);
        return true;
    }
    let doc = json::member(params,"textDocument");
    let uri = string_field(doc,"uri");
    if uri.len == 0 { reject(id,-32601,"Method not found"); return true; }
    var idx = 0;
    while idx < server.docs.len && get(server,server.docs[idx].uri) != uri { idx++; }
    if idx == server.docs.len {
        if method != "textDocument/didOpen" { reject(id,-32602,"Document is not open"); return true; }
        server.docs.push(Doc {uri:save(server.data,uri),..});
    }
    var d = server.docs[idx];
    if method == "textDocument/didChange" && int_field(doc,"version") <= d.version { return true; }
    if one_of(method,"textDocument/didOpen textDocument/didChange textDocument/didSave textDocument/didClose") {
        // An imported buffer can change the type of a binding in any other
        // open module, including through a dependency that is closed.
        for other,j in server.docs {
            if j == idx || find(get(server,other.text),"import ") < 0 { continue; }
            cancel(server,server.docs[j],false);
            server.docs[j].due = clock_ns()+50000000;
        }
    }
    if method == "textDocument/didClose" {
        cancel(server,d);
        d.items = save(server.data,"[]");
        publish(server,d);
        finish_pulls(server,uri,"","");
        server.docs[idx] = server.docs[server.docs.len-1];
        server.docs.resize(server.docs.len-1);
    } else if one_of(method,"textDocument/didOpen textDocument/didChange") {
        let version = int_field(doc,"version");
        var text = string_field(doc,"text");
        cancel(server,d,false);
        d.due = clock_ns();
        if method == "textDocument/didChange" {
            let changes = json::member(params,"contentChanges");
            if changes {
                var change = changes.first;
                while change {
                    text = string_field(change,"text");
                    change .= change.next;
                }
            }
            d.due += 50000000;
        }
        d.text = save(server.data,text);
        d.version = version;
        server.docs[idx] = d;
    } else if method == "textDocument/didSave" {
        cancel(server,d,false);
        d.due = clock_ns();
        server.docs[idx] = d;
    } else if method == "textDocument/diagnostic" {
        if string_field(params,"identifier") == "squid-performance" {
            let address = string_field(params,"squidEntryUri");
            let entry = file_path(address);
            if json::member(params,"squidEntryUri") &&
               (!starts_with(address,"file:///") || !ends_with(entry,".sq") || !file_exists(entry)) {
                reject(id,-32602,"Expected a local .sq file URI for squidEntryUri");
                return true;
            }
            let findings = pull_performance(server,uri,get(server,d.text),entry);
            if findings.len == 0 { reject(id,-32603,"Could not run compiler performance checks"); }
            else { report(id,findings); }
        } else if d.due == 0 { report(id,get(server,d.items)); }
        else { server.pulls.push(Pull {save(server.data,id),d.uri}); }
    } else if id.len > 0 {
        if method == "textDocument/completion" {
            let text = get(server,d.text);
            let result = intrinsic_completion(text,offset(text,json::member(params,"position")));
            if result.len > 0 { reply(id,result); return true; }
        }
        if method == "textDocument/completion" && d.live != 0 && d.completes && d.due == 0 {
            var native = str("[");
            let pos = offset(get(server,d.text),json::member(params,"position"));
            if !complete(server,d,pos,native) { stop_live(d); }
            server.docs[idx] = d;
            if native.len > 1 { native.push(']'); reply(id,native); return true; }
        }
        if one_of(method,"textDocument/references textDocument/prepareRename textDocument/rename") {
            let result = references(server,method,params,uri,get(server,d.text));
            if method == "textDocument/rename" && result[..] == "null" { reject(id,-32602,"Invalid, conflicting or unresolved rename"); }
            else { reply(id,result); }
            return true;
        }
        let result = document_feature(server,method,params,uri,get(server,d.text));
        if result.len > 0 { reply(id,result); }
        else { reject(id,-32601,"Method not found"); }
    }
    return true;
}

fn lsp(options: u8[:][:]) -> i32 {
    prepare_stdio();
    var docs: Doc[>..<] = [];
    var pulls: Pull[>..<] = [];
    var data: u8[>..] = [];
    var root: u8[>..] = [];
    let server = Session {docs,pulls,data,options,root};
    var shutdown = false;
    var limit = 1048576;
    loop {
        var pending = false;
        for doc in docs { if doc.due != 0 { pending = true; break; } }
        if !pending || input_ready(10) == 1 {
            var body: u8[>..] = [];
            if !frame(body) || !dispatch(server,body,shutdown) { break; }
        }
        check_buffers(server);
        if data.len > limit { compact(server); limit = 1048576+data.len*2; }
    }
    for i in docs.len { cancel(server,docs[i]); }
    if !shutdown { return 1; }
    return 0;
}
