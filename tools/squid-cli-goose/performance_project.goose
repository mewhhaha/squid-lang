// Resolve a user-selected consumer without running a generator, package
// manager, Pen executable or project command. Squid manifests take priority.
import std;
import json;
import source;
import project;
import wire;
import parse.token;

// Use the compiler's own test entry points. Never make a helper live
// by inventing a public wrapper or calling it with a guessed argument.
fn select_entry(w: const Word[:], test_mode: bool&) -> bool {
    var tests = false;
    var exported = false;
    for t,i in w {
        if t.indent != 0 { continue; }
        if t.tag == squid_parse_token::comment && starts_with(t.text,"//") {
            let name,_ = test_directive(t.text);
            if one_of(name,"flags rejects rejects-message") { return false; }
        }
        if !t.starts_statement { continue; }
        if t.text == "io" || (t.text == "pub" && at(w,i+1) == "io") { exported = true; }
        if t.text == "test" { tests = true; }
    }
    test_mode = tests && !exported;
    return tests || exported;
}

fn setting_path(root: Text, value: Text) -> u8[>..] {
    if value.len == 0 || find(value,"\0") >= 0 { return []; }
    if starts_with(value,"/") || (value.len > 2 && value[1] == ':') { return str(value); }
    return str(root,"/",value);
}

// Read only the data settings supported by serve-project. Unknown switches
// may change generated code. Do not silently measure a different build.
fn supported(obj: json::Node&, fields: Text = "") -> bool {
    match obj.val {
        Obj => {},
        _ => { return false; },
    }
    var item = obj.first;
    while item {
        if item.key.len == 0 || (fields.len > 0 && !one_of(item.key,fields)) { return false; }
        var next = item.next;
        while next {
            if item.key == next.key { return false; }
            next .= next.next;
        }
        item .= item.next;
    }
    return true;
}

fn array_setting(items: json::Node&) -> bool {
    match items.val {
        Arr => { return true; },
        _ => { return false; },
    }
}

// The project protocol needs absolute asset roots and virtual module paths.
// Unsupported definitions are never silently dropped from a checked build.
fn asset_fields(out: u8[>..]&, root: Text, assets: json::Node&) -> bool {
    out.append(",\"nativeAssets\":{\"roots\":[");
    if !supported(assets,"roots imports") { return false; }
    let roots = json::member(assets,"roots");
    if roots {
        if !array_setting(roots) { return false; }
        var item = roots.first;
        while item {
            let value,_ = json::as_string(item);
            let dir = setting_path(root,value);
            if dir.len == 0 { return false; }
            out.append(quote(dir));
            item .= item.next;
            if item { out.push(','); }
        }
    }
    out.append("],\"imports\":[");
    let defs = json::member(assets,"imports");
    if defs {
        if !array_setting(defs) { return false; }
        var def = defs.first;
        while def {
            if !supported(def,"module path kind") { return false; }
            let module = setting_path(root,string_field(def,"module"));
            let path = setting_path(root,string_field(def,"path"));
            let kind = string_field(def,"kind");
            if module.len == 0 || path.len == 0 || kind != "text" || !ends_with(module,".sq") { return false; }
            format(out,"{\"module\":",quote(module),",\"path\":",quote(path),",\"kind\":\"text\"}");
            def .= def.next;
            if def { out.push(','); }
        }
    }
    out.append("]}");
    return true;
}

fn pen_settings(cmd: u8[>..]&, entry: Text, root: Text, settings: json::Node&, request: u8[>..]&) -> bool {
    if !supported(settings,"std imports tests runtimeIndexChecks inferenceBudget nativeAssets storage parallelDispatch") {
        return false;
    }
    let parallel = json::member(settings,"parallelDispatch");
    if parallel {
        let enabled,ok = json::as_bool(parallel);
        if !ok || enabled { return false; }
    }
    let stdroot = str(home(),"/std");
    let sdk = json::member(settings,"std");
    if sdk {
        let path,_ = json::as_string(sdk);
        let configured = setting_path(root,path);
        if !matching_paths(configured,stdroot,true) { return false; }
    }
    let index_checks = json::member(settings,"runtimeIndexChecks");
    let runtime,is_bool = json::as_bool(index_checks);
    if index_checks && !is_bool { return false; }
    if runtime { cmd.append("--runtime-index-checks\0"); }
    let value = json::member(settings,"inferenceBudget");
    let budget,is_integer = json::as_i64(value);
    if value && (!is_integer || budget <= 0) { return false; }
    if budget > 0 { format(cmd,"--inference-budget\0",budget,"\0"); }
    var flags: u8[>..] = [];
    let imports = json::member(settings,"imports");
    if imports {
        if !supported(imports) { return false; }
        var dep = imports.first;
        while dep {
            let value,_ = json::as_string(dep);
            let path = setting_path(root,value);
            if path.len == 0 || !ends_with(dep.key,"/") || dep.key == "std/" ||
               find(dep.key,"=") >= 0 || find(dep.key,"\0") >= 0 { return false; }
            format(flags,"--alias\0",dep.key,"=",path,"\0");
            dep .= dep.next;
        }
    }
    var args: u8[:][>..] = [];
    var from = 0;
    for b,i in flags {
        if b == 0 { args.push(flags[from..i]); from = i+1; }
    }
    request.append(open_request(entry,args));
    if request.len == 0 { return false; }
    request.resize(request.len-1);
    let storage = json::member(settings,"storage");
    if storage {
        if !supported(storage,"temporaryBytes persistentBytes transportBytes ownerCapacity") { return false; }
        request.append(",\"storage\":{");
        var field = storage.first;
        while field {
            let v,ok = json::as_i64(field);
            if !ok || v < 0 { return false; }
            format(request,quote(field.key),":",v);
            field .= field.next;
            if field { request.push(','); }
        }
        request.push('}');
    }
    let assets = json::member(settings,"nativeAssets");
    if assets && !asset_fields(request,root,assets) { return false; }
    request.push('}');
    return true;
}

fn lint_project(cmd: u8[>..]&, entry: Text, explicit: bool, request: u8[>..]&) -> bool {
    if !default_library(entry,true) { return false; }
    if explicit {
        var manifest: u8[>..] = [];
        let _ = find_manifest(entry,manifest);
        if manifest.len == 0 {
            let root = find_manifest(entry,manifest,"pen.json");
            if manifest.len > 0 {
                var nodes: json::Node[>..] = [];
                var strings: u8[>..] = [];
                let doc,err = json::parse(manifest,nodes,strings);
                if err.len > 0 { return false; }
                let compiler = json::member(doc,"compiler");
                let settings = json::member(compiler,"settings");
                if string_field(compiler,"plugin") != "squid" || !settings { return false; }
                return pen_settings(cmd,entry,root,settings,request);
            }
        }
    }
    var args: u8[:][>..] = [];
    project_defaults(cmd,entry,args,"serve-project");
    return true;
}
