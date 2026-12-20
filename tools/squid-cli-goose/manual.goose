import std;
import os;
import source;
import project;

fn manual(argv: u8[:][:]) -> i32 {
    if argv.len > 3 { return fail("Expected a single topic",2); }
    let explain = argv[1] == "explain";
    var query: u8[>..] = [];
    if argv.len == 3 { query.append(argv[2]); }
    let list = one_of(query,"--list --help -h");
    let topics = "rules types control collections ownership simd operators effects comptime errors cli";
    var file = str("/docs/language/guide.md");
    var heading: u8[>..] = [];
    if explain {
        file.resize(0);
        file.append("/skills/squid-diagnostics/SKILL.md");
        if !list && query.len > 0 {
            to_upper(query);
            for i in query.len { if query[i] == '-' { query[i] = '_'; } }
            format(heading,query,"\n");
        }
    } else if list {
        print(str("Usage: squid guide [--cheatsheet | --idioms | --list | <topic>]\n",topics," streams"));
        return 0;
    } else if query.len > 0 {
        to_lower(query);
        if query[..] == "streams" { heading.append("Single-use streams"); }
        else {
            var index = -1;
            for topic,i in split(topics,' ') { if topic == query[..] { index = i; } }
            let ids = [1,2,3,1,2,4,5,6,7,8,7];
            var idioms = one_of(query,"--idioms idioms");
            if index >= 0 {
                format(heading,ids[index],". ");
                idioms = index >= 3 && index <= 9;
            } else if !idioms && !one_of(query,"--cheatsheet cheatsheet") { return fail(str("Unknown topic: ",query)); }
            file.resize(0);
            if idioms { file.append("/IDIOMS.md"); } else { file.append("/CHEATSHEET.md"); }
        }
    }
    var text: u8[>..] = [];
    if !read_file(str(home(),file),text) { return fail(str("Cannot read ",file)); }
    if heading.len == 0 && !explain { write_stdout(text); return 0; }
    if query[..] == "streams" {
        for section in split(text,"\n### ") {
            if starts_with(section,heading) { print(str("### ",trim_end(section))); return 0; }
        }
    }
    for section in split(text,"\n## ") {
        let title,_,_ = split_once(section,'\n');
        if heading.len == 0 {
            if title.len > 0 && title[0] >= 'A' && title[0] <= 'Z' { print(title); }
        } else if starts_with(section,heading) {
            print(str("## ",trim_end(section)));
            return 0;
        }
    }
    if heading.len != 0 { return fail(str("Unknown topic: ",query)); }
    return 0;
}
