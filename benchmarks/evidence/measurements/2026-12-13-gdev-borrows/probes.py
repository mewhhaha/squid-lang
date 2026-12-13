"""Reproduce the declaration and ownership traces using disposable compiler builds."""
import argparse
from hashlib import sha256
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from scripts.integration.gdev_project import gdev_project
from scripts.integration.project_client import ProjectClient


def declarations(file, source):
    source = source.replace("import ", "import support.io;\nimport ", 1)
    if file == "check/check":
        marker = "recursive fn scheduledFrame("
        source = source.replace(marker, """fn traceBody(self_:Engine&,tag:const u8[:],id:u32,start:u64,work:i64) {
    let elapsed=squid_native::thread_cpu_ns()-start;
    var data:u8[>..<]=[];
    data.append(tag);
    decimal(data,self_.unit);data.push(32);
    decimal(data,self_.tree.span(id).start);data.push(32);
    decimal(data,self_.tree.span(id).end);data.push(32);
    decimal(data,elapsed as u32);data.push(32);
    decimal(data,(self_.inference_transitions-work) as u32);
    data.push(10);let _=squid_io::write_all(squid_io::Writer{2},data[..]);
}
""" + marker)
        for tag, anchor, node in [
            ("D", "let references,error=squid_reuse_global_references::discover(", "self_.bindings[binding].declaration"),
            ("I", "let value,error=self_.inferDeclarationNode(root);", "root"),
            ("F", "let err=self_.finishGlobal(frame,value);", "frame.id"),
        ]:
            i = source.index(anchor, source.index(marker))
            j = source.index(";", i) + 1
            start = "let work0=self_.inference_transitions;let cpu0=squid_native::thread_cpu_ns();"
            end = f'traceBody(self_,"PROBE{tag} ",{node},cpu0,work0);'
            source = source[:i] + start + source[i:j] + end + source[j:]
    elif file == "direct/lambda_sets":
        marker = "    components_(a);"
        source = source.replace(marker, """    for item in a.globals {
        let m .= g.units[item.unit - 1];
        let body .= m.body(item.binding);
        if body {
            var data:u8[>..<]=[];
            data.append("PROBEL ");
            squid_check_check::decimal(data,m.unit);data.push(32);
            squid_check_check::decimal(data,body.span.start);data.push(32);
            squid_check_check::decimal(data,body.span.end);data.push(32);
            if item.reachable {data.push(49);}else {data.push(48);}
            data.push(32);data.append(m.name(body.declaration_name));
            data.push(10);let _=squid_io::write_all(squid_io::Writer{2},data[..]);
        }
    }
""" + marker)
    else:
        marker = " let before=self_.diagnostics.items.len;let source=self_.source.unit(unit);"
        source = source.replace(marker, """ var data:u8[>..<]=[];data.append("PROBEM ");check::decimal(data,unit);data.push(32);
 data.append(self_.source.symbols.get(self_.source.unit(unit).filename));data.push(10);
 let _=squid_io::write_all(squid_io::Writer{2},data[..]);
""" + marker)
    return source


def ownership(source):
    source = source.replace("import check.core;", "import check.core;\nimport support.io;")
    marker = "fn check(module:"
    source = source.replace(marker, """fn probeMask(prefix:const u8[:],unit:u32,binding:u32,mask:u32) {
 var data:u8[>..<]=[];
 data.append(prefix);
 squid_check_check::decimal(data,unit);data.push(32);
 squid_check_check::decimal(data,binding);data.push(32);
 squid_check_check::decimal(data,mask);data.push(10);
 let _=squid_io::write_all(squid_io::Writer{2},data[..]);
}
""" + marker)
    lines = []
    for line in source.splitlines(True):
        if "let kept = paramNonEscapingMask(" in line:
            args = "m.unit,binding,0" if "Mask(self_" in line else "module.unit,body.binding,1"
            lines.append(f'    probeMask("PROBES ",{args});\n')
        lines.append(line)
    source = "".join(lines)
    for anchor, binding in [("let holder = lends(self_, m, n.ty) || (unresolved", "binding"),
                            ("let holder = lends(self_, m, result);", "callee_binding")]:
        i = source.index("let base = self_.captured.len;", source.index(anchor))
        log = f'if holder {{ probeMask("PROBEQ ",m.unit,{binding},non_esc); }}\n    '
        source = source[:i] + log + source[i:]
    return source


class Trace(ProjectClient):
    def _collect_stderr(self):
        for line in self._child.stderr:
            if line.startswith(b"PROBE"):
                self.output.write(line)
            else:
                self._stderr = (self._stderr + line)[-65536:]


def observe(folder, inputs, out, mode):
    compiler = folder / "compiler-goose"
    for name in ("src", "native", "tools"):
        shutil.copytree(Path("compiler-goose") / name, compiler / name)
    shutil.copy("compiler-goose/build.py", compiler)
    (folder / "std").symlink_to(Path("std").resolve())
    path = compiler / "src/check/uniqueness.goose"
    if mode != "after":
        path.write_bytes(subprocess.check_output(
            ["git", "show", "d669e8ff:compiler-goose/src/check/uniqueness.goose"]))
    release = mode == "declarations"
    if release:
        for name in ("check/check", "direct/lambda_sets", "reuse/project_check_module"):
            src = compiler / ("src/" + name + ".goose")
            src.write_text(declarations(name, src.read_text()))
    else:
        path.write_text(ownership(path.read_text()))
    goose = Path(os.environ["GOOSEW_BIN"]).resolve()
    cmd = [sys.executable, compiler / "build.py", "--goose", goose, "--stdlib", goose.parent / "stdlib"]
    subprocess.run(cmd + (["--release"] if release else []), cwd=folder, check=True)
    config = gdev_project(inputs / "gdev", "std", "src/main.sq", compiler / "build/squidc-goose")
    for n in range(1, 6 if release else 2):
        name = f"release-trace{n}" if release else mode + ".txt"
        with (out / name).open("wb") as stream:
            Trace.output = stream
            with Trace(**config, frontend_workers=8 if release else 1, profile_backend=True) as client:
                result = client.build(timeout_ms=300000)
                assert result.success and result.stats["freshModules"] == 341
                print(name, sha256(result.wasm).hexdigest())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", type=Path)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    for mode in ("declarations", "before", "after"):
        with tempfile.TemporaryDirectory() as tmp:
            observe(Path(tmp), args.inputs, args.out, mode)
