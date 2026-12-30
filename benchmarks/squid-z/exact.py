"""Offline equality-only checker for issue 333. No part of this runs in squidc.

JSON lines: [tags, slots], then one definition per line (zero-based IDs),
then ["infer", linear], ["share", linear, k] or ["result", linear].
A definition is ["slot", i], ["tag", i], ["if", [[atom, atom], ...], yes, no],
["linear", linear] or ["pack", linear]. A linear is [[coefficient, earlier ID], ...].
"""
import argparse
from dataclasses import asdict, dataclass
import json
from pathlib import Path
import sys


@dataclass(frozen=True)
class Limits:
    rows: int = 256
    pairs: int = 32768
    bits: int = 65536
    literal_bits: int = 4096
    counts: int = 500000
    witness_steps: int = 10000
    work: int = 30000000
    source_bytes: int = 1048576


class Stop(Exception):
    def __init__(self, status, reason, **details):
        self.report = dict(status=status, reason=reason, **details)


def require(ok, reason):
    if not ok:
        raise Stop("invalid_ir", reason)


def index(i, size):
    require(type(i) is int and 0 <= i < size, "index out of range")
    return i


def sequence(x, length=None):
    require(isinstance(x, list) and (len(x) == length if length is not None else x),
            "expected a nonempty list of the declared arity")
    return x


def count(d, q, equations, prefix):
    """Nonnegative roots are free slots, negative roots are pinned tags."""
    free = d - len(prefix)
    parent = {}

    def find(x):
        if 0 <= x < len(prefix):
            return -1 - prefix[x]
        while x in parent:
            parent[x] = parent.get(parent[x], parent[x])
            x = parent[x]
        return x

    for a, b in equations:
        x, y = find(a), find(b)
        if x == y:
            continue
        if x < 0 and y < 0:
            return 0
        if x < 0:
            x, y = y, x
        parent[x] = y
        free -= 1
    return q ** free


class Checker:
    def __init__(self, limits=Limits()):
        self.limits = limits
        self.work = self.pairs = self.counts = self.witness_steps = self.bits = 0
        self.definitions = []    # source ID -> sparse combination of checked rows
        self.rows = []           # primitive pieces, or the sparse input to a pack
        self.gram = []           # lower triangle, including distinct packed rows
        self.line = 1

    def charge(self, name, amount=1):
        used = getattr(self, name) + amount
        if used > getattr(self.limits, name):
            raise Stop("inconclusive", name)
        setattr(self, name, used)

    def room(self, bits):
        if bits > self.limits.bits:
            raise Stop("inconclusive", "bits")

    def record(self, value):
        self.bits = max(self.bits, value.bit_length())
        return value

    def mul(self, a, b):
        self.room(a.bit_length() + b.bit_length())
        return self.record(a * b)

    def add(self, a, b):
        self.room(max(a.bit_length(), b.bit_length()) + 1)
        return self.record(a + b)

    def power(self, a, k):
        self.room(a.bit_length() * k)
        return self.record(a ** k)

    def atom(self, x):
        kind, i = sequence(x, 2)
        if kind == "tag":
            return -1 - index(i, self.q)
        if kind == "slot":
            return index(i, self.d)
        raise Stop("unsupported", "atom")

    def primitive(self, row):
        if row[0] != "if":
            return [(1, (), self.atom(row))]
        _, tests, yes, no = sequence(row, 4)
        guard = tuple(tuple(self.atom(a) for a in sequence(eq, 2)) for eq in sequence(tests))
        a, b = self.atom(yes), self.atom(no)
        return [(1, (), b), (1, guard, a), (-1, guard, b)]

    def linear(self, terms):
        out = {}
        for term in sequence(terms):
            c, previous = sequence(term, 2)
            require(type(c) is int, "coefficient is not an integer")
            if c.bit_length() > self.limits.literal_bits:
                raise Stop("inconclusive", "literal_bits")
            for i, weight in self.definitions[index(previous, len(self.definitions))].items():
                self.charge("work")
                out[i] = self.add(out.get(i, 0), self.mul(c, weight))
                if not out[i]:
                    del out[i]
        return out

    def dot(self, terms):
        total = 0
        for a, b in terms:
            self.charge("work")
            total = self.add(total, self.mul(a, b))
        return total

    def append(self, matrix, prefix=()):
        """A triangular recurrence also handles a new primitive after a pack."""
        i = len(matrix)
        row = self.rows[i]
        line = []
        for j in range(i):
            other = self.rows[j]
            if isinstance(row, dict):
                n = self.dot((c, matrix[max(h, j)][min(h, j)]) for h, c in row.items())
            elif isinstance(other, dict):
                n = self.dot((c, line[h]) for h, c in other.items())
            else:
                n = 0
                for a, left, x in row:
                    for b, right, y in other:
                        self.charge("counts")
                        self.charge("work", 1 + len(left) + len(right))
                        m = count(self.d, self.q, left + right + ((x, y),), prefix)
                        n = self.add(n, a * b * m)
            assert 0 <= n <= self.size
            line.append(n)
        line.append(self.power(self.q, self.d - len(prefix)))
        matrix.append(line)

    def mass(self, c):
        return self.dot((a, 1) for a in c.values())

    def weighted(self, c, value):
        return self.dot((self.mul(a, b), value(max(i, j), min(i, j)))
                        for i, a in c.items() for j, b in c.items())

    def defect(self, c, k):
        # The mass check is a separate premise, including at intermediate packs.
        if self.mass(c) != 1:
            raise Stop("mass_failure", "non-unit mass")
        n = self.weighted(c, lambda i, j: self.power(self.gram[i][j], k))
        n = self.add(n, -self.power(self.size, k))
        assert n >= 0
        return n

    def infer(self, c):
        if self.mass(c) != 1:
            raise Stop("mass_failure", "non-unit mass")
        if self.weighted(c, lambda i, j: int(self.gram[i][j] == self.size)) == 1:
            return "unlimited"
        for k in range(1, (len(c) + 1).bit_length()):
            if self.defect(c, k):
                return k - 1
        raise AssertionError("support bound violated")

    def define(self, row, diagnostic=False):
        kind = sequence(row)[0]
        if kind in ("linear", "pack"):
            c = self.linear(sequence(row, 2)[1])
            if kind == "linear":
                self.definitions.append(c)
                return
            mass = self.mass(c)
            defect = self.defect(c, 1) if mass == 1 else None
            if mass != 1 or defect:
                details = self.counterexample(c, mass, 1) if diagnostic else {}
                raise Stop("invalid_pack", "non-ordinary intermediate", requested=1, supported=0,
                           mass=mass, defect=defect, **details)
            fn = c
        else:
            fn = self.primitive(row)
        i = len(self.rows)
        self.charge("pairs", i + 1)
        self.rows.append(fn)
        self.append(self.gram)
        self.definitions.append({i: 1})

    def replies(self, c, calls):
        """Group whole answer tuples. Each occurrence of a pack is ONE function."""
        def accumulate(out, key, value):
            self.charge("work")
            out[key] = self.add(out.get(key, 0), value)
            if not out[key]:
                del out[key]

        columns = []
        for call in calls:
            values = []
            for row in self.rows:
                self.charge("work")
                if isinstance(row, dict):
                    grouped = {}
                    for i, a in row.items():
                        accumulate(grouped, values[i], a)
                    (answer, weight), = grouped.items()
                    assert weight == 1
                else:
                    def read(x):
                        return call[x] if x >= 0 else -1 - x

                    _, tests, yes = row[0 if len(row) == 1 else 1]
                    self.charge("work", len(tests))
                    answer = read(yes if all(read(x) == read(y) for x, y in tests) else row[0][2])
                values.append(answer)
            columns.append(values)
        out = {}
        for i, a in c.items():
            accumulate(out, tuple(column[i] for column in columns), a)
        return out

    def witness(self, c, k):
        # Each prefix splits the remaining nonnegative defect into q summands.
        calls = []
        alive = {(i, j) for i in c for j in c if i >= j}
        for remaining in reversed(range(k)):
            prefix = []
            factors = {p: self.power(self.gram[p[0]][p[1]], remaining) for p in alive}
            for slot in range(self.d):
                for tag in range(self.q):
                    self.charge("witness_steps")
                    prefix.append(tag)
                    matrix = []
                    for _ in self.rows:
                        self.append(matrix, prefix)

                    def agreement(i, j):
                        return self.mul(matrix[i][j], factors.get((i, j), 0))

                    delta = self.add(self.weighted(c, agreement),
                                     -self.power(self.q, self.d * remaining + self.d - slot - 1))
                    assert delta >= 0
                    if delta:
                        break
                    prefix.pop()
                else:
                    raise AssertionError("positive parent has no positive child")
            calls.append(tuple(prefix))
            alive = {(i, j) for i, j in alive if matrix[i][j]}
        return calls

    def counterexample(self, c, mass, k):
        if mass == 1:
            calls = self.witness(c, k)
        else:
            self.charge("witness_steps", self.d)
            calls = [(0,) * self.d]
        return dict(witness=calls, replies=sorted(self.replies(c, calls).items()))

    def check(self, lines, diagnostic=False):
        header, *body = lines
        tags, slots = sequence(header, 2)
        for names in (tags, slots):
            require(all(isinstance(x, str) and x for x in sequence(names))
                    and len(names) == len(set(names)), "invalid domain")
        self.q, self.d = len(tags), len(slots)
        self.size = self.power(self.q, self.d)
        require(len(body) >= 2, "missing definition or goal")
        if len(body) - 1 > self.limits.rows:
            raise Stop("inconclusive", "rows")
        for self.line, row in enumerate(body[:-1], 2):
            self.define(row, diagnostic)
        self.line = len(lines)
        kind = sequence(body[-1])[0]
        if kind not in ("infer", "result", "share"):
            raise Stop("unsupported", "goal")
        goal = sequence(body[-1], 3 if kind == "share" else 2)
        c = self.linear(goal[1])
        k = goal[2] if kind == "share" else 1
        require(type(k) is int and 1 <= k <= 32, "grade out of range")
        mass = self.mass(c)
        if mass != 1:
            result = dict(status="mass_failure", mass=mass, supported=0)
        elif kind == "infer":
            return dict(status="proved", supported=self.infer(c))
        else:
            defect = self.defect(c, k)
            if not defect:
                return dict(status="proved", requested=k, defect=0)
            result = dict(status="insufficient_grade", requested=k, supported=self.infer(c),
                          defect=defect)
        if diagnostic:
            result.update(self.counterexample(c, mass, result["supported"] + 1))
        return result

    def stats(self):
        packs = sum(isinstance(row, dict) for row in self.rows)
        return dict(primitive=len(self.rows) - packs, packed=packs, pairs=self.pairs,
                    counts=self.counts, work=self.work, bits=self.bits, witness_steps=self.witness_steps)


def run(source, limits=Limits(), diagnostic=False):
    proof = Checker(limits)

    def number(token):
        if len(token.lstrip("-")) > 1 + limits.literal_bits * 30103 // 100000:
            raise Stop("inconclusive", "literal_bits")
        return int(token)

    raw = []
    try:
        if isinstance(source, str):
            source = source.encode()
        if len(source) > limits.source_bytes:
            raise Stop("inconclusive", "source_bytes")
        lines = []
        raw = source.splitlines(keepends=True)
        if len(raw) > limits.rows + 2:
            raise Stop("inconclusive", "rows")
        for proof.line, line in enumerate(raw, 1):
            lines.append(json.loads(line, parse_int=number))
        require(lines, "empty input")
        proof.line = 1
        result = proof.check(lines, diagnostic)
    except Stop as stop:
        result = stop.report
    except (ValueError, RecursionError):
        result = dict(status="invalid_ir", reason="invalid JSON")
    result.update(line=proof.line, stats=proof.stats(), limits=asdict(limits))
    if result["status"] != "proved" and 1 <= proof.line <= len(raw):
        start = sum(map(len, raw[:proof.line - 1]))
        result["span"] = [start, start + len(raw[proof.line - 1].rstrip(b"\r\n"))]
        if 1 < proof.line < len(raw):
            result["row"] = proof.line - 2
    return result


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("input", type=Path)
    cli.add_argument("--witness", action="store_true")
    for option, default in asdict(Limits()).items():
        cli.add_argument("--" + option.replace("_", "-"), type=int, default=default)
    args = vars(cli.parse_args())
    path, witness = args.pop("input"), args.pop("witness")
    limits = Limits(**args)
    if any(v < 0 for v in args.values()) or limits.literal_bits > 12000:
        cli.error("negative limit or literal_bits above 12000")
    with path.open("rb") as file:
        report = run(file.read(limits.source_bytes + 1), limits, witness)
    # Large exact results can exceed the interpreter's default decimal print limit.
    sys.set_int_max_str_digits(max(4300, limits.bits // 3 + 10))
    print(json.dumps(report, sort_keys=True))
    sys.exit({"proved": 0, "inconclusive": 2, "invalid_ir": 3, "unsupported": 3}.get(report["status"], 1))
