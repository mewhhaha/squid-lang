"""Read the project settings Pen uses for Gdev compilation."""

import argparse
import json
import os
from pathlib import Path
import time

LIGHTING_LEAF = "src/effects/lighting_look.sq"
LIGHTING_PRESET = "const proposed = $Look { sun: true,"


def gdev_project(root, std_root, entry, executable=None):
    root, std_root = Path(os.path.abspath(root)), Path(os.path.abspath(std_root))
    project = json.loads((root / "pen.json").read_bytes())
    compiler = project["compiler"]
    settings = compiler["settings"]
    if executable is None:
        executable = root / project["plugins"][compiler["plugin"]]["run"]["squidc"]
    assets = settings["nativeAssets"]

    def under_root(path):
        return os.path.abspath(root / path)

    return {
        "executable": os.path.abspath(executable),
        "entry": under_root(entry),
        "std_root": str(std_root),
        "prelude": str(std_root / "prelude.sq"),
        "imports": {name: under_root(path) for name, path in settings["imports"].items()},
        "native_assets": {
            "roots": [under_root(path) for path in assets["roots"]],
            "imports": [{**item, "module": under_root(item["module"]), "path": under_root(item["path"])}
                        for item in assets["imports"]],
        },
        "inference_budget": settings.get("inferenceBudget"),
        "runtime_index_checks": settings.get("runtimeIndexChecks", False),
        "storage": settings.get("storage"),
    }


def lighting_source(root):
    leaf = Path(root) / LIGHTING_LEAF
    original = leaf.read_bytes().decode("utf-8")
    if original.count(LIGHTING_PRESET) != 1:
        raise ValueError("Expected one proposed lighting preset")
    return leaf, original


def bounded_int(option, minimum, maximum):
    def parse(value):
        try:
            number = int(value)
            if minimum <= number <= maximum:
                return number
        except ValueError:
            pass
        raise argparse.ArgumentTypeError(
            f"{option} must be an integer from {minimum} to {maximum}"
        )
    return parse


def elapsed_ms(start):
    return (time.perf_counter() - start) * 1000
