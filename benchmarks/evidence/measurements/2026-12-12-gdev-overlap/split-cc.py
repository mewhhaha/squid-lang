#!/usr/bin/env python3
"""Build a probe quickly using Goose's separate translation units."""
from concurrent.futures import ThreadPoolExecutor
import os
import subprocess
import sys

args = sys.argv[1:]
if "-c" not in args or not any(a.endswith("/squid_goose.c") for a in args):
    os.execvp("clang", ["clang", *args])

count = 10
assert args[-2] == "-o"
out = args[-1]


def compile_part(index):
    path = out + str(index)
    subprocess.run(["clang", *args[:-1], path, f"-DG_UNITS={count}", f"-DG_UNIT={index}"],
                   check=True)
    return path


with ThreadPoolExecutor(count) as pool:
    objects = list(pool.map(compile_part, range(count)))
subprocess.run(["ld", "-r", "-o", out, *objects], check=True)
