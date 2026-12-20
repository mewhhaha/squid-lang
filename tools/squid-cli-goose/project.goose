import std;
import os;
import json;
import source;

extern fn spawn_process(argv: Text, input: Text, capture: i64 = 0) -> i64 = "squid_start";
extern fn wait_process(child: i64, mode: i64) -> i64 = "squid_wait";
extern fn read_process(child: i64, buf: u8[:], errors: i64 = 0) -> i64 = "squid_read";
extern fn close_process(child: i64) = "squid_close";

fn drain(child: i64, out: u8[>..]&, errors: i64) {
    var buf: u8[8192] = [0;8192];
    loop {
        let n = read_process(child,buf,errors);
        if n == 0 { break; }
        out.append(buf[..n]);
    }
}

fn collect(child: i64, out: u8[>..]&) {
    drain(child,out,0);
    close_process(child);
}

fn string_field(n: json::Node?, key: Text) -> Text {
    let v,_ = json::as_string(json::member(n,key));
    return v;
}

fn int_field(n: json::Node?, key: Text) -> i64 {
    let v,_ = json::as_i64(json::member(n,key));
    return v;
}

fn cache_directory(name: Text, dir: u8[>..]&) -> bool {
    if !env("XDG_CACHE_HOME",dir) && !env("LOCALAPPDATA",dir) {
        if !env("HOME",dir) || dir.len == 0 { return false; }
        dir.append("/.cache");
    }
    if dir.len == 0 || !make_dir(dir) { return false; }
    format(dir,"/",name);
    return make_dir(dir);
}

fn home() -> u8[>..] {
    var root: u8[>..] = [];
    if env("SQUID_HOME",root) { return root; }
    // resource_dir ends in a separator. Keep the prelude path free of
    // bin/.. so live projects and imports identify the same standard library.
    let dir = resource_dir();
    return str(parent(dir[..dir.len-1]));
}

fn tool(key: Text, name: Text) -> u8[>..] {
    var path: u8[>..] = [];
    if env(key,path) { return path; }
    let dir = resource_dir();
    if file_exists(str(dir,name,".exe")) { return str(dir,name,".exe"); }
    if name == "squidc" && !file_exists(str(dir,name)) {
        let release = str(home(),"/compiler-goose/build/squidc-goose");
        if file_exists(release) { return release; }
        if file_exists(str(release,".exe")) { return str(release,".exe"); }
        if file_exists(str(release,"-dev.exe")) { return str(release,"-dev.exe"); }
        return str(release,"-dev");
    }
    return str(dir,name);
}

fn parent(path: Text) -> Text {
    let slash = max(rfind(path,"/"),rfind(path,"\\"));
    if slash < 0 { return "."; }
    if slash == 0 { return path[..1]; }
    return path[..slash];
}

fn find_manifest(entry: Text, manifest: u8[>..]&) -> u8[>..] {
    var root = absolute(parent(entry));
    for i in 64 {
        if read_file(str(root,"/squid.json"),manifest) { break; }
        let dir = parent(root);
        if dir == root[..] { break; }
        root.resize(dir.len);
    }
    return root;
}

fn project_defaults(cmd: u8[>..]&, entry: Text, options: u8[:][:]) {
    var manifest: u8[>..] = [];
    let root = find_manifest(entry,manifest);
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let config,_ = json::parse(manifest,nodes,decoded);
    var stdroot = str(home(),"/std");
    let deps = json::member(config,"dependencies");
    if deps {
        var dep = deps.first;
        while dep {
            let path = string_field(dep,"path");
            let _,short = json::as_string(dep);
            let git = short || string_field(dep,"git").len > 0;
            if package_name(dep.key) && (path.len > 0 || git) {
                var dir = str(root,"/",path);
                if git && path.len == 0 { format(dir,".squid/packages/",dep.key); }
                if starts_with(path,"/") { dir.resize(0); dir.append(path); }
                if dep.key == "std" {
                    stdroot.resize(0);
                    stdroot.append(dir);
                    if file_exists(str(dir,"/std/prelude.sq")) { stdroot.append("/std"); }
                } else {
                    if is_dir(str(dir,"/lib")) { dir.append("/lib"); }
                    let prefix = str(dep.key,"/=");
                    var overridden = false;
                    for val,i in options {
                        if i > 0 && options[i-1] == "--alias" && starts_with(val,prefix) { overridden = true; }
                    }
                    if !overridden { format(cmd,"--alias\0",prefix,dir,"\0"); }
                }
            }
            dep .= dep.next;
        }
    }
    var has_std = false;
    var has_prelude = false;
    for opt,i in options {
        if opt == "--std-root" && i+1 < options.len {
            has_std = true;
            stdroot.resize(0);
            stdroot.append(options[i+1]);
        }
        if opt == "--prelude" { has_prelude = true; }
    }
    if !has_std { format(cmd,"--std-root\0",stdroot,"\0"); }
    if !has_prelude {
        let p = json::member(config,"prelude");
        let value,valid = json::as_string(p);
        cmd.append("--prelude\0");
        if p && (!valid || value == "none") { cmd.append("none"); }
        else if valid && value != "std" { format(cmd,root,"/",value); }
        else { format(cmd,stdroot,"/prelude.sq"); }
        cmd.push(0);
    }
}

fn compile_project(action: Text, entry: Text, dest: Text, options: u8[:][:], extra: Text = "", capture: i64 = 0) -> i64 {
    var cmd = str(tool("SQUIDC_BIN","squidc"),"\0",action,"\0",entry,"\0");
    if dest.len > 0 { format(cmd,dest,"\0"); }
    for opt in options {
        if opt != "--json" && opt != "--stdio" { format(cmd,opt,"\0"); }
    }
    project_defaults(cmd,entry,options);
    cmd.append(extra);
    return spawn_process(cmd,"",capture);
}

extern fn cwd(buf: u8[:]) -> i64 = "squid_cwd";

fn absolute(path: Text) -> u8[>..] {
    if starts_with(path,"/") || (path.len > 2 && path[1] == ':') { return str(path); }
    var buf: u8[32768] = [0;32768];
    let len = cwd(buf);
    if len == 0 { return str(path); }
    if path == "." { return str(buf[..len]); }
    return str(buf[..len],"/",path);
}

fn command(cmd: Text, result: u8[>..]&) -> i32 {
    let child = spawn_process(cmd,"");
    if child == 0 { return fail("Could not start external command"); }
    let status = wait_process(child,1);
    collect(child,result);
    return status as i32;
}
