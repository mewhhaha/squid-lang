"""Build a profile-guided Squid compiler with two ordinary release builds."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

COMPILER = Path(__file__).resolve().parents[1]
ROOT = COMPILER.parent
TRAINING = (
    "checked-grid/hills.sq",
    "goose/ports/custom_hash.sq",
    "goose/ports/sort_merge.sq",
    "idiomatic/expression_eval.sq",
    "goose/ports/mandelbrot.sq",
)
INK_TRAINING = (
    "ui_headless.sq",
    "typed_services.sq",
    "working_sets.sq",
    "word-persist.sq",
    "volumetrics.sq",
    "ui_controls.sq",
    "ui_focus.sq",
)


def train_ink(trainer, ink):
    # Use the same runtime index checks and test exports as the project client.
    # A single worker keeps the profile counters in the process that writes them.
    sys.path.insert(0, str(ROOT))
    from scripts.integration.project_client import ProjectClient

    for name in INK_TRAINING:
        with ProjectClient(executable=trainer, entry=ink / "tests" / name,
                           std_root=ROOT / "std", prelude=ROOT / "std/prelude.sq",
                           imports={"ink/": ink / "lib"}, inference_budget=20_000_000,
                           test_mode=True, runtime_index_checks=True, frontend_workers=1) as client:
            result = client.build(timeout_ms=60_000)
            if not result.success:
                sys.exit(f"Training failed on {name}\n{result.diagnostics}")
            # A normal exit flushes Clang's profile before the next test.
            client.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--goose", required=True)
    parser.add_argument("--stdlib", required=True)
    parser.add_argument("--output", type=Path, default=COMPILER / "build/squidc-goose-pgo")
    parser.add_argument("--ink-root", type=Path,
                        help="use IR profiling and include this Ink checkout's project tests")
    parser.add_argument("--target-cpu", help="pass this -march target to Clang")
    parser.add_argument("--units", type=int, default=1,
                        help="C translation units to compile side by side in both builds (default: 1)")
    args = parser.parse_args()
    profdata = shutil.which("llvm-profdata")
    if not profdata:
        parser.error("llvm-profdata from the Clang toolchain is required")
    training = [ROOT / "benchmarks" / source for source in TRAINING]
    sources = training.copy()
    if args.ink_root:
        ink = args.ink_root.resolve()
        sources.extend(ink / "tests" / name for name in INK_TRAINING)
    for source in sources:
        if not source.is_file():
            parser.error(f"missing training source {source}")

    # build.py writes the identity into its source tree. Keep both PGO passes
    # in a private tree so regular builds can run at the same time.
    (COMPILER / "build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=COMPILER / "build", prefix="pgo-") as work:
        tree = Path(work)
        (tree / "std").mkdir()
        for module in (ROOT / "std").glob("*.sq"):
            shutil.copy2(module, tree / "std")
        work = tree / "compiler-goose"
        work.mkdir()
        shutil.copytree(COMPILER / "src", work / "src")
        shutil.copytree(COMPILER / "native", work / "native")
        shutil.copytree(COMPILER / "tools", work / "tools",
                        ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copy2(COMPILER / "build.py", work)
        build = [sys.executable, str(work / "build.py"), "--release",
                 "--goose", args.goose, "--stdlib", args.stdlib, "--cc", "clang",
                 "--units", str(args.units),
                 "--stage-timeout", "600", "--total-timeout", "780"]
        if args.target_cpu:
            build.append(f"--cflag=-march={args.target_cpu}")
        trainer = work / "trainer"
        if args.ink_root:
            # ProjectClient isolates the child environment. Give the trainer
            # a private default profile directory for the project sessions.
            project_profiles = work / "projects"
            generation = [f"--cflag=-fprofile-generate={project_profiles}",
                          "--cflag=-fprofile-update=atomic"]
            # Clang 23 can crash in jump threading on the compiler's profile.
            optimization = [
                "--cflag=-mllvm", "--cflag=-jump-threading-threshold=0",
                "--cflag=-mllvm", "--cflag=-jump-threading-phi-threshold=0",
            ]
            use = "-fprofile-use"
        else:
            generation = ["--cflag=-O0", "--cflag=-fprofile-instr-generate"]
            optimization = []
            use = "-fprofile-instr-use"
        subprocess.run([*build, *generation, "--output", trainer], check=True)
        profiles = []
        for index, source in enumerate(training):
            profile = work / f"train-{index}.profraw"
            result = subprocess.run(
                [trainer, "build-project", source,
                 work / "training.wasm", "--std-root", ROOT / "std",
                 "--prelude", ROOT / "std/prelude.sq", "--frontend-workers", "1"],
                timeout=20, capture_output=True, text=True,
                env={**os.environ, "LLVM_PROFILE_FILE": str(profile)})
            if result.returncode:
                sys.exit(f"Training failed on {source}\n{result.stdout}{result.stderr}")
            profiles.append(profile)
        if args.ink_root:
            # Exclude the bootstrap's prepare-prelude profile.
            for path in project_profiles.glob("*.profraw"):
                path.unlink()
            train_ink(trainer, ink)
            generated = sorted(project_profiles.glob("*.profraw"))
            if not generated:
                sys.exit("Ink training produced no profile")
            profiles.extend(generated)

        merged = work / "training.profdata"
        subprocess.run([profdata, "merge", "-o", merged, *profiles], check=True, timeout=30)
        # build.py fingerprints the C flags. Include the actual profile contents
        # in that identity without encoding the temporary directory's name.
        digest = hashlib.sha256(merged.read_bytes()).hexdigest()
        profile_name = f"{digest}.profdata"
        merged.rename(work / profile_name)
        print(f"Training profile SHA-256 {digest}", flush=True)
        subprocess.run([*build, *optimization, f"--cflag={use}=../{profile_name}",
                        "--output", args.output.resolve()], check=True)


if __name__ == "__main__":
    main()
