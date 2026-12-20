import std;
import os;
import json;
import source;
import project;

// Keep unrecognized manifest values intact, including generator and test
// configuration. Only rewrite the object containing the edited entry.
fn update_object(src: Text, name: Text, value: Text, result: u8[>..]&) -> bool {
    var r = json::reader(src);
    var found = false;
    var comma = false;
    result.append("{\n");
    json::each_member(r) { key =>
        let start = r.pos;
        json::skip(r);
        if key == name { found = true; }
        else {
            if comma { result.append(",\n"); }
            format(result,"  \"",key,"\": ",trim(src[start..r.pos]));
            comma = true;
        }
    }
    if !json::finish(r) { return false; }
    if value.len > 0 {
        if comma { result.append(",\n"); }
        format(result,"  ",quote(name),": ",value);
    } else if !found { return false; }
    result.append("\n}");
    return true;
}

fn change_dependency(src: Text, argv: u8[:][:]) -> i32 {
    if argv.len < 4 || !package_name(argv[3]) { return fail("Expected a dependency name",2); }
    let name = argv[3];
    var value: u8[>..] = [];
    if argv[2] == "add" {
        if argv.len < 5 { return fail("Expected --path DIR or GIT_URL[#REF]",2); }
        if argv[4] == "--path" {
            if argv.len != 6 { return fail("Expected --path DIR",2); }
            format(value,"{\"path\":",quote(argv[5]),"}");
        } else {
            let url,rev,has = split_once(argv[4],'#');
            format(value,"{\"git\":",quote(url));
            if argv.len == 7 && argv[5] == "--ref" { format(value,",\"ref\":",quote(argv[6])); }
            else if argv.len != 5 { return fail("Expected --ref REV",2); }
            else if has { format(value,",\"ref\":",quote(rev)); }
            value.push('}');
        }
    }
    var r = json::reader(src);
    var deps: u8[>..] = [];
    json::each_member(r) { key =>
        let pos = r.pos;
        json::skip(r);
        if key == "dependencies" { deps.append(src[pos..r.pos]); }
    }
    if deps.len == 0 { deps.append("{}"); }
    var changed: u8[>..] = [];
    var result: u8[>..] = [];
    if !json::finish(r) || !update_object(deps,name,value,changed) || !update_object(src,"dependencies",changed,result) {
        return fail(str("Cannot update dependency ",name," in squid.json"));
    }
    result.push('\n');
    if !write_file_atomic("squid.json",result) { return fail("Cannot write squid.json"); }
    print(str("Updated squid.json for ",name));
    return 0;
}

fn install_git(name: Text, url: Text, rev: Text, lock: u8[>..]&) -> bool {
    if !make_dir(".squid") || !make_dir(".squid/packages") { return false; }
    if starts_with(rev,"-") || contains(url,0 as u8) || contains(rev,0 as u8) { return false; }
    let dir = str(".squid/packages/",name);
    var output: u8[>..] = [];
    if is_dir(dir) {
        if command(str("git\0-C\0",dir,"\0remote\0get-url\0origin\0"),output) != 0 || trim(output) != url { return false; }
        if command(str("git\0-C\0",dir,"\0fetch\0--quiet\0"),output) != 0 { return false; }
    } else if command(str("git\0clone\0--quiet\0--\0",url,"\0",dir,"\0"),output) != 0 { return false; }
    if rev.len > 0 && command(str("git\0-C\0",dir,"\0checkout\0--quiet\0",rev,"\0"),output) != 0 { return false; }
    output.resize(0);
    if command(str("git\0-C\0",dir,"\0rev-parse\0HEAD\0"),output) != 0 { return false; }
    if lock.len > 0 { lock.append(",\n"); }
    let refname = if rev.len == 0 { "HEAD" } else { rev };
    format(lock,"    ",quote(name),": {\"source\":",quote(url),",\"ref\":",quote(refname),",\"revision\":",quote(trim(output)),"}");
    return true;
}

fn packages(argv: u8[:][:]) -> i32 {
    if argv.len < 3 || one_of(argv[2],"-h --help") {
        print("Usage: squid pkg <init|add|remove|install|list|check> [args...]");
        return 0;
    }
    let action = argv[2];
    if action == "init" {
        if file_exists("squid.json") { return fail("squid.json already exists"); }
        let dir = absolute(".");
        let start = max(rfind(dir,"/"),rfind(dir,"\\"))+1;
        let name = if argv.len > 3 { str(argv[3]) } else { str(dir[start..]) };
        if !write_file_atomic("squid.json",str("{\n  \"name\": ",quote(name),",\n  \"dependencies\": {}\n}\n")) { return fail("Cannot create squid.json"); }
        if !file_exists("main.sq") && !write_file_atomic("main.sq","io main (): U32 => return 42\n") { return fail("Cannot create main.sq"); }
        print("Created squid.json");
        return 0;
    }
    if !one_of(action,"add remove list install check") { return fail("Unknown package command",2); }
    var src: u8[>..] = [];
    if !read_file("squid.json",src) { return fail("Cannot read squid.json"); }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root,err = json::parse(src,nodes,decoded);
    if err.len != 0 { return fail(err); }
    if one_of(action,"add remove") { return change_dependency(src,argv); }
    var lock: u8[>..] = [];
    let deps = json::member(root,"dependencies");
    if deps {
        var dep = deps.first;
        while dep {
            let name = dep.key;
            if !package_name(name) { return fail("Invalid package name"); }
            let path = string_field(dep,"path");
            let spec,short = json::as_string(dep);
            let base,tag,_ = split_once(spec,'#');
            let url = if short { base } else { string_field(dep,"git") };
            let rev = if short { tag } else { string_field(dep,"ref") };
            if path.len > 0 {
                if action != "list" && !is_dir(path) { return fail(str("Missing dependency ",name," at ",path)); }
                print(str(name," -> path:",path));
            } else if url.len > 0 {
                if action == "install" && !install_git(name,url,rev,lock) { return fail(str("Cannot install ",name)); }
                if action == "check" && !is_dir(str(".squid/packages/",name)) { return fail(str("Missing dependency ",name)); }
                print(str(name," -> git:",url,"#",rev));
            } else { return fail(str("Invalid dependency ",name)); }
            dep .= dep.next;
        }
    }
    if action == "install" && lock.len > 0 {
        if !write_file_atomic("squid.lock",str("{\n  \"version\": 1,\n  \"packages\": {\n",lock,"\n  }\n}\n")) { return fail("Cannot save squid.lock"); }
    }
    return 0;
}
