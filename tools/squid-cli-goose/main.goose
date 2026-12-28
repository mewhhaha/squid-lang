import performance;
import generators;
import wasm_build;
import aot;
import doc;
import packages;
import version;
import manual;
import runner;
import runtime;
import lsp;
import features;
import std;
import os;
import source;
import formatter;
import lint;
import project;

struct Options {
    fmt: bool = false, check: bool = false, stdout: bool = false, stdin: bool = false,
    json: bool = false, deny: bool = false, performance: bool = true, cache: bool = true, simplify: bool = false, entry: Text = "",
}
struct Stats { files: i64 = 0, changed: i64 = 0, warnings: i64 = 0, hints: i64 = 0 }

fn scan_file(opts: Options, batch: LintBatch&, roots: LibraryRoots&, path: Text, s: Text) {
    var w: Word[>..] = [];
    var layout: u32[>..] = [];
    let valid = scan(s,w,layout);
    let first = batch.issues.len;
    lint(s,w,batch.issues,batch.messages,path,true,roots);
    batch.files.push(LintFile {path,s,first,batch.issues.len,..});
    if opts.performance && valid { collect_probes(batch,w,opts.entry); }
}

// A project frame cannot contain two overlays of the same file. Discovery
// retains repeated arguments, including aliases. Compare source bytes
// before asking the OS whether two differently spelled paths coincide.
fn repeated_file(paths: const Text[:], ends: const i64[:], data: Text, path: Text, src: Text) -> bool {
    var from = 0;
    for end,i in ends {
        if path == paths[i] || (src.len > 0 && data[from..end] == src && matching_paths(path,paths[i])) {
            return true;
        }
        from = end;
    }
    return false;
}

// Preserve path order, and keep project overlays well below the 64 MiB
// frame limit. Independent entries and rewriting visits remain sequential.
fn lint_files(opts: Options, stats: Stats&, paths: const Text[:], out: u8[>..]&) -> bool {
    var roots = LibraryRoots {..};
    let share = opts.entry.len > 0 && opts.performance && !opts.simplify;
    var next = 0;
    while next < paths.len {
        let start = next;
        var ends: i64[>..] = [];
        var data: u8[>..] = [];
        while next < paths.len {
            let path = paths[next];
            var src: u8[>..] = [];
            if !read_file(path,src) || (opts.simplify && !rewrite(path,src,roots)) {
                write_stderr(str("Failed to process ",path,"\n"));
                return false;
            }
            if next > start && (src.len+data.len > 16777216 ||
               repeated_file(paths[start..next],ends,data,path,src)) { break; }
            data.append(src);
            ends.push(data.len);
            next++;
            if !share || data.len >= 16777216 || ends.len >= 1024 { break; }
        }
        var batch = LintBatch {..};
        var from = 0;
        for end,i in ends {
            scan_file(opts,batch,roots,paths[start+i],data[from..end]);
            from = end;
        }
        if opts.performance && !performance_lint(batch,opts.entry,share && opts.cache) {
            let path = if share { opts.entry } else { paths[start] };
            write_stderr(str("Could not complete compiler performance checks for ",path,"\n"));
        }
        for f in batch.files {
            report_file(opts,stats,f.path,f.source,batch.issues[f.first..f.end],batch.messages,out);
        }
        stats.files += ends.len;
    }
    return true;
}

fn report_file(opts: Options, stats: Stats&, path: Text, s: Text, issues: const Issue[:],
               messages: Text, out: u8[>..]&) {
    var line = 1;
    var col = 1;
    var pos = 0;
    for d in issues {
        while pos < d.start {
            if s[pos] == '\n' { line++; col = 1; }
            else if (s[pos] & 192) != 128 { col++; }
            pos++;
        }
        let sev = if d.hint { "hint" } else { "warning" };
        let msg = message(d,messages);
        if opts.json {
            if stats.warnings+stats.hints > 0 { out.push(','); }
            format(out,"{\"file\":",quote(path),",\"line\":",line,",\"col\":",col,",\"start\":",d.start,",\"end\":",d.end);
            format(out,",\"severity\":",quote(sev),",\"code\":",quote(d.code),",\"message\":",quote(msg),"}");
        } else {
            format(out,path,":",line,":",col,": ",sev," [",d.code,"] ",msg,"\n");
        }
        if d.hint { stats.hints++; } else { stats.warnings++; }
    }
}

fn rewrite(path: Text, src: u8[>..]&, roots: LibraryRoots&) -> bool {
    var w: Word[>..] = [];
    var layout: u32[>..] = [];
    if !scan(src,w,layout) { return true; }
    var issues: Issue[>..] = [];
    var messages: u8[>..] = [];
    lint(src,w,issues,messages,path,true,roots);
    let next = simplify(src,issues);
    if next[..] == src[..] { return true; }
    if !write_file_atomic(path,next) { return false; }
    src.resize(0);
    src.append(next);
    return true;
}

fn format_file(opts: Options, stats: Stats&, path: Text) -> bool {
    var s: u8[>..] = [];
    if opts.stdin { read_stdin(s); }
    else if !read_file(path,s) { return false; }
    stats.files++;
    let result = format_source(s);
    if opts.stdout || (opts.stdin && !opts.check) { write_stdout(result); }
    else if s[..] != result[..] {
        stats.changed++;
        if opts.check {
            if !opts.stdin { write_stderr(str("needs formatting: ",path,"\n")); }
        } else if !write_file_atomic(path,result) { return false; }
    } else if !opts.check && !valid_syntax(s) {
        write_stderr(str("Invalid syntax. File left unchanged: ",path,"\n"));
        return false;
    }
    return true;
}

fn editor(argv: u8[:][:]) -> i32 {
    var opts = Options {..};
    opts.fmt = argv[1] == "fmt";
    var paths: Text[>..] = [];
    var need_entry = false;
    for a in argv[2..] {
        if need_entry {
            if !ends_with(a,".sq") || !file_exists(a) { return fail("Expected an existing .sq file after --entry",2); }
            opts.entry = a;
            need_entry = false;
            continue;
        }
        if one_of(a,"--help -h") {
            if opts.fmt { print("Usage: squid fmt [--check] [--stdout] [--stdin] <FILE.sq|DIR...>"); }
            else { print("Usage: squid lint [--entry FILE.sq] [--no-cache] [--no-performance] [--simplify] [--json] [--deny-warnings] <FILE.sq|DIR...>"); }
            return 0;
        }
        if opts.fmt && one_of(a,"--stdin -") { opts.stdin = true; }
        else if opts.fmt && a == "--check" { opts.check = true; }
        else if opts.fmt && a == "--stdout" { opts.stdout = true; }
        else if !opts.fmt && a == "--entry" {
            if opts.entry.len > 0 { return fail("Expected one --entry",2); }
            need_entry = true;
        }
        else if !opts.fmt && a == "--no-cache" { opts.cache = false; }
        else if !opts.fmt && a == "--no-performance" { opts.performance = false; }
        else if !opts.fmt && a == "--json" { opts.json = true; }
        else if !opts.fmt && a == "--deny-warnings" { opts.deny = true; }
        else if !opts.fmt && a == "--simplify" { opts.simplify = true; }
        else if starts_with(a,"-") { return fail(str("Unknown option for squid ",argv[1],": ",a),2); }
        else { paths.push(a); }
    }
    if need_entry { return fail("Missing file after --entry",2); }
    if opts.stdin && paths.len > 0 { return fail("Cannot combine --stdin with paths",2); }
    if paths.len == 0 {
        if opts.fmt && !opts.stdin { return fail("Expected a file, directory or --stdin",2); }
        paths.push(".");
    }
    var stats = Stats {..};
    var out: u8[>..] = [];
    var names: u8[>..] = [];
    if !opts.stdin && !discover(paths,names) { return fail("Cannot list source directory"); }
    if opts.fmt {
        for path in paths {
            if !format_file(opts,stats,path) { return fail(str("Failed to process ",path)); }
        }
        if opts.check && stats.changed > 0 { return 1; }
        if !opts.stdin && !opts.stdout {
            if opts.check { print(str(stats.files," file(s) formatted cleanly")); }
            else { print(str("Formatted ",stats.changed," of ",stats.files," file(s)")); }
        }
    } else {
        if !lint_files(opts,stats,paths,out) { return 1; }
        if opts.json { print(str("[",out,"]")); }
        else if stats.warnings+stats.hints == 0 { print(str("lint: ",stats.files," file(s) clean")); }
        else {
            write_stdout(out);
            print(str("lint: ",stats.warnings," warning(s), ",stats.hints," hint(s) across ",stats.files," file(s)"));
        }
        if opts.deny && stats.warnings > 0 { return 1; }
    }
    return 0;
}

fn project_command(argv: u8[:][:], aot: Aot, build: WasmBuild) -> i32 {
    if argv.len < 3 { return fail("Expected a Squid source file",2); }
    let entry = argv[2];
    var dest: u8[>..] = [];
    var pos = 3;
    var action: Text = "check-project";
    if argv[1] != "check" {
        action = "build-project";
        if argv[1] == "dependencies" { action = "dependencies"; }
        if argv.len > 3 && !starts_with(argv[3],"-") { dest.append(argv[3]); pos++; }
        else if argv[1] == "build" && ends_with(entry,".sq") { format(dest,entry[..entry.len-3],".wasm"); }
        else { return fail("Expected an output path",2); }
        if dest[..] == entry { return fail("Output must differ from source",2); }
    }
    var machine = false;
    for arg in argv[pos..] { if arg == "--json" { machine = true; } }
    if build.policy_args.len > 0 { return checked_build(entry,dest,argv[pos..],build,machine); }
    if build.level.len > 0 {
        let code = staged_build(entry,dest,argv[pos..],build,machine);
        if code == 0 && aot.enabled { return save_native(aot,entry,dest); }
        return code;
    }
    var out: u8[>..] = [];
    let cache = action == "build-project" && build.cache;
    let status = compile_sync(action,entry,dest,argv[pos..],out,machine,"","",cache);
    if status == 0 && aot.enabled { return save_native(aot,entry,dest); }
    if machine { write_stdout(out); }
    else if status != 0 { write_stderr(out); }
    else if action == "check-project" { print(str("checked  ",entry)); }
    else { print(str("ok  ",entry)); }
    return status as i32;
}

fn main() {
    let argv = args();
    if argv.len < 2 || one_of(argv[1],"--help -h") {
        print("Usage: squid <run|test|exports|validate|check|build|dependencies|fmt|lint|lsp|guide|idioms|explain|doc|pkg|aot> [options]");
        print("  squid guide     Learn the language with runnable examples");
        print("  squid idioms    Find a recipe by topic");
        return;
    }
    if one_of(argv[1],"--version -V") { print(str("squid ",cli_version," (Goose wtime)")); return; }
    if argv[1] == "doc" { exit(doc_command(argv)); }
    if argv[1] == "aot" {
        var cmd = str(tool("WTIME_AOT_BIN","wtime-aot"),"\0");
        for arg in argv[2..] { format(cmd,arg,"\0"); }
        var result: u8[>..] = [];
        let status = command(cmd,result);
        write_stdout(result);
        exit(status);
    }
    if argv[1] == "pkg" { exit(packages(argv)); }
    if one_of(argv[1],"guide idioms explain") { exit(manual(argv)); }
    if argv[1] == "lsp" && argv.len > 2 && one_of(argv[2],"--help -h") { print("Usage: squid lsp [--stdio] [project options]"); return; }
    var native = Aot {..};
    var checks: u8[>..] = [];
    var build = WasmBuild {..};
    if argv[1] == "check" && argv.len == 3 && one_of(argv[2],"--help -h") {
        print("Usage: squid check ENTRY.sq [--explain-proofs] [project options]");
        print("--explain-proofs runs strict bounds checking and explains the first missing proof.");
        return;
    }
    if argv[1] == "build" && argv.len == 3 && one_of(argv[2],"--help -h") {
        print("Usage: squid build ENTRY.sq [OUTPUT.wasm] [--explain-proofs] [--no-cache] [--wasi [--export NAME] [--wasi-buffered-stdin]] [--wasm-opt[=O2|O3|O4|Os|Oz|none]] [--aot [--opt=fast|peak] [-o OUT]] [project options]");
        print("Plain guest checks (Python 3 and wasm2wat): --function NAME [--require no-indirect|no-owner|no-growth|no-scratch|no-bounds] [--max-scratch BYTES] [--max-journal BYTES] [--max-payload BYTES] [--json]");
        return;
    }
    if one_of(argv[1],"run build") {
        var filtered: u8[:][>..] = [];
        let status = aot_options(argv,filtered,native);
        if status != 0 { exit(status); }
        if argv[1] == "run" { exit(runtime_command(filtered,native)); }
        var project_args: u8[:][>..] = [];
        let code = build_options(filtered,project_args,build,checks,native.enabled);
        build.policy_args = checks;
        if code != 0 { exit(code); }
        if native.enabled && build.wasi { exit(fail("--wasi and --aot cannot be combined",2)); }
        exit(project_command(project_args,native,build));
    }
    if one_of(argv[1],"validate exports") { exit(runtime_command(argv,native)); }
    if argv[1] == "test" { exit(test_command(argv)); }
    if argv[1] == "lsp" { exit(lsp(argv[2..])); }
    if one_of(argv[1],"check dependencies") { exit(project_command(argv,native,build)); }
    if one_of(argv[1],"fmt lint") { exit(editor(argv)); }
    exit(fail(str("Unknown command: ",argv[1]),2));
}
