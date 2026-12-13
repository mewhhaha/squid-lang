"""Use the same absolute library path for every fresh build in a comparison."""
from contextlib import contextmanager
import shutil
import subprocess


def prepare(directory):
    old = shutil.copytree("std", directory / "before")
    for name in ["index.sq", "sort.sq", "README.md"]:
        (old / name).write_bytes(subprocess.check_output(["git", "show", "99ac5493:std/" + name]))
    return old, shutil.copytree("std", directory / "after")


@contextmanager
def library(snapshot):
    std = snapshot.rename(snapshot.parent / "std")
    try:
        yield std
    finally:
        std.rename(snapshot)
