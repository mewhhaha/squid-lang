"""Generate independent inputs from the published pdf-lib 1.17.1 lockfile."""
import argparse
import hashlib
from pathlib import Path
import re
import tarfile
import urllib.request

LOCK = "1ee25ea1250a44d0f188c66083a24af096f3fed77c1236ff95537dd7eb6f324c"
CORE = """0.0.4294967295 0.4294967295.0 0.4294967295.4294967295
2147483647.0.0 2147483648.0.0 4294967294.0.0 4294967295.0.0
4294967295.4294967295.4294967295 21.34.55 21.34.56""".split()
PRE = """0 1 2 9 10 11 99 100 4294967295 4294967296 9007199254740992 9007199254740993
18446744073709551615 18446744073709551616 99999999999999999999 100000000000000000000
- -- -0 0a 00a 1a 2a 10a 01-rc A Z a z alpha alpha.1 alpha.2 alpha.10 alpha.beta
beta beta.2 beta.11 rc.1 rc.1.0 rc.1.0.0 rc.1.0.a rc.1.0.A""".split()
BUILD = """+0 +00 +1 +a +a.0 +build.123 +exp.sha.5114f85
-alpha+foo -alpha+bar -alpha.1+123 -rc.1+1 -rc.1+2""".split()
extra = CORE + ["21.34.55-" + x for x in PRE] + ["21.34.55" + x for x in BUILD]
assert len(extra) == 64


def versions(lock):
    assert hashlib.sha256(lock).hexdigest() == LOCK
    entries = re.findall(r'^  version "(.+)"', lock.decode(), re.M)
    assert len(entries) == 593 and len(set(entries)) == 236
    data = []
    for version in sorted(set(entries)) + extra:
        main, _, build = version.partition("+")
        numeric, _, pre = main.partition("-")
        parts = numeric.split(".")
        assert len(parts) == 3 and all(p.isdigit() for p in parts)
        data.append("|".join([*parts, pre, build]))
    return "\n".join(data).encode()


def fetch():
    url = "https://registry.npmjs.org/pdf-lib/-/pdf-lib-1.17.1.tgz"
    with urllib.request.urlopen(url, timeout=60) as response:
        with tarfile.open(fileobj=response, mode="r|gz") as archive:
            for entry in archive:
                if entry.name == "package/yarn.lock" and entry.isfile():
                    return archive.extractfile(entry).read()
    raise ValueError("missing yarn.lock")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("out", type=Path)
    cli.add_argument("--lock", type=Path)
    args = cli.parse_args()
    args.out.write_bytes(versions(args.lock.read_bytes() if args.lock else fetch()))
