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
    let patterns = "collections streams ownership blocks simd parallel batches operators effects comptime errors";
    let basics = "rules types control cli";
    let idioms = argv[1] == "idioms";
    var file: Text = "/docs/language/guide.md";
    var heading: u8[>..] = [];
    if explain {
        file = "/skills/squid-diagnostics/SKILL.md";
        if !list && query.len > 0 {
            to_upper(query);
            for i in query.len { if query[i] == '-' { query[i] = '_'; } }
            format(heading,query,"\n");
        }
    } else if list {
        if idioms {
            print(str("Usage: squid idioms [--list | <topic>]\n",patterns));
        } else {
            print(str("Usage: squid guide [--full | --cheatsheet | --idioms | --list | <topic>]\n",basics," ",patterns));
        }
        if query[..] != "--list" {
            print("Run squid guide for the language tour or squid guide --full for the reference.");
            print("Run squid idioms for recipes. Shared topics print the same recipe in both commands.");
        }
        return 0;
    } else {
        to_lower(query);
        let pattern = one_of(query,patterns);
        let basic = !idioms && one_of(query,basics);
        if pattern || (idioms && query.len == 0) || (!idioms && one_of(query,"--idioms idioms")) {
            file = "/IDIOMS.md";
        } else if basic || (!idioms && one_of(query,"--cheatsheet cheatsheet")) {
            file = "/CHEATSHEET.md";
        } else if idioms || (query.len > 0 && query[..] != "--full") {
            return fail(str("Unknown topic: ",query));
        }
        if pattern || basic { heading.append(query); }
    }
    var text: u8[>..] = [];
    if !read_file(str(home(),file),text) { return fail(str("Cannot read ",file)); }
    if heading.len == 0 && !explain {
        if !idioms && query.len == 0 {
            let end = find(text,"\n## Quick reference");
            if end < 0 { return fail("Missing guide reference heading"); }
            write_stdout(text[..end]);
        } else { write_stdout(text); }
        return 0;
    }
    for section in split(text,"\n## ") {
        let title,_,_ = split_once(section,'\n');
        if heading.len == 0 {
            if title.len > 0 && title[0] >= 'A' && title[0] <= 'Z' { print(title); }
        } else {
            // The first word of each guide or idiom heading is its topic key.
            if explain {
                if !starts_with(section,heading) { continue; }
            } else {
                let key,_,_ = split_once(title,' ');
                var topic = str(key);
                to_lower(topic);
                if topic[..] != heading[..] { continue; }
            }
            print(str("## ",trim_end(section)));
            return 0;
        }
    }
    if heading.len != 0 { return fail(str("Unknown topic: ",query)); }
    return 0;
}
