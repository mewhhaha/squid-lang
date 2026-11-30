#!/usr/bin/env python3
"""Replay the Suite 1 LRU trace through a set-associative data-cache model."""

import argparse
from collections import OrderedDict
import json

MASK64 = (1 << 64) - 1
LINE = 64


class Cache:
    def __init__(self, size, ways):
        self.ways = ways
        self.sets = [OrderedDict() for _ in range(size // (ways * LINE))]

    def misses(self, line):
        bucket = self.sets[line % len(self.sets)]
        if line in bucket:
            bucket.move_to_end(line)
            return False
        if len(bucket) == self.ways:
            bucket.popitem(last=False)
        bucket[line] = None
        return True


class Memory:
    def __init__(self, l1_kib, l2_kib):
        self.l1 = Cache(l1_kib * 1024, 8)
        self.l2 = Cache(l2_kib * 1024, 8)
        self.accesses = self.l1_misses = self.l2_misses = 0

    def access(self, address):
        self.accesses += 1
        line = address // LINE
        if self.l1.misses(line):
            self.l1_misses += 1
            self.l2_misses += self.l2.misses(line)

    def counts(self):
        return {
            "field_accesses": self.accesses,
            "l1_misses": self.l1_misses,
            "l2_misses": self.l2_misses,
        }


class Table:
    def __init__(self, memory, capacity):
        self.memory = memory
        self.mask = max(16, 1 << (2 * capacity - 1).bit_length()) - 1
        self.items = {}

    def home(self, key):
        return (((key * 0x9E3779B97F4A7C15) & MASK64) >> 24) & self.mask

    def read(self, slot):
        self.memory.access(slot * 8)
        return self.items.get(slot)

    def put(self, slot, entry):
        self.memory.access(slot * 8)
        self.items[slot] = entry

    def find(self, key):
        at = self.home(key)
        while (entry := self.read(at)) is not None and entry[0] != key:
            at = (at + 1) & self.mask
        return at, entry

    def erase(self, hole, move):
        at = (hole + 1) & self.mask
        while (entry := self.read(at)) is not None:
            home = self.home(entry[0])
            if ((hole - home) & self.mask) < ((at - home) & self.mask):
                self.put(hole, entry)
                move(hole, entry)
                hole = at
            at = (at + 1) & self.mask
        self.memory.access(hole * 8)
        del self.items[hole]
        return hole


class Linked:
    """Eight-byte hash entries and sixteen-byte linked nodes with a freelist."""

    def __init__(self, table):
        self.table = table
        self.memory = table.memory
        self.nodes = [(0, 0, 0, 1), (0, 0, 0, 1)]
        self.free = []
        self.base = (table.mask + 1) * 8
        self.free_base = self.base + (table.mask // 2 + 3) * 16

    def node(self, index, field):
        self.memory.access(self.base + index * 16 + field * 4)
        return self.nodes[index]

    def link(self, index, field, target):
        node = self.node(index, field)
        self.nodes[index] = node[:field] + (target,) + node[field + 1:]

    def unlink(self, index):
        key, value, prev, nxt = self.node(index, 2)
        self.node(index, 3)
        self.link(prev, 3, nxt)
        self.link(nxt, 2, prev)
        return key, value

    def prepend(self, key, value, index):
        first = self.node(0, 3)[3]
        self.memory.access(self.base + index * 16)
        self.nodes[index] = (key, value, 0, first)
        self.link(first, 2, index)
        self.link(0, 3, index)

    def erase(self, at, index):
        self.unlink(index)
        self.table.erase(at, lambda *_: None)
        self.memory.access(self.free_base + len(self.free) * 4)
        self.free.append(index)

    def step(self, key, delete, capacity):
        at, entry = self.table.find(key)
        if delete:
            if entry is not None:
                self.erase(at, entry[1])
                return "removed"
            return None
        if entry is not None:
            _, value = self.unlink(entry[1])
            self.node(entry[1], 1)
            self.prepend(key, value + 1, entry[1])
            return "hit"
        if len(self.table.items) == capacity:
            index = self.node(1, 2)[2]
            old_key = self.node(index, 0)[0]
            expired, _ = self.table.find(old_key)
            self.erase(expired, index)
            at, _ = self.table.find(key)
        if self.free:
            self.memory.access(self.free_base + (len(self.free) - 1) * 4)
            index = self.free.pop()
        else:
            index = len(self.nodes)
            self.nodes.append(None)
        self.prepend(key, key % 1000, index)
        self.table.put(at, (key, index))
        return "miss"

    def entries(self):
        index = self.node(0, 3)[3]
        while index != 1:
            key, value, _, index = self.node(index, 0)
            yield key, value


class Packed:
    """Eight-byte hash entries and four-byte backreferences."""

    def __init__(self, table, bounded):
        self.table = table
        self.memory = table.memory
        size = table.mask + 1
        self.mask = (size if size >= 1 << 23 else size * 2) - 1 if bounded else None
        self.base = size * 8
        self.history = {}
        self.read = self.write = 0

    def position(self, cursor):
        return cursor if self.mask is None else cursor & self.mask

    def backref(self, index):
        self.memory.access(self.base + index * 4)
        return self.history[index]

    def record(self, index, at):
        self.memory.access(self.base + index * 4)
        self.history[index] = at

    def repair(self, at, entry):
        self.record(entry[2], at)

    def live(self, cursor):
        stamp = self.position(cursor)
        at = self.backref(stamp)
        entry = self.table.read(at)
        return (at, entry) if entry is not None and entry[2] == stamp else (at, None)

    def compact(self):
        next_write = self.read
        for cursor in range(self.read, self.write):
            at, entry = self.live(cursor)
            if entry is not None:
                key, value, _ = entry
                stamp = self.position(next_write)
                self.record(stamp, at)
                self.table.put(at, (key, value, stamp))
                next_write += 1
        self.write = next_write

    def step(self, key, delete, capacity):
        at, entry = self.table.find(key)
        if delete:
            if entry is not None:
                self.table.erase(at, self.repair)
                return "removed"
            return None
        if self.mask is not None and self.write - self.read > self.mask:
            self.compact()
        if entry is None:
            value = key % 1000
            if len(self.table.items) == capacity:
                while True:
                    expired, old = self.live(self.read)
                    self.read += 1
                    if old is not None:
                        break
                hole = self.table.erase(expired, self.repair)
                mask = self.table.mask
                home = self.table.home(key)
                if ((hole - home) & mask) < ((at - home) & mask):
                    at = hole
        else:
            value = entry[1] + 1
        stamp = self.position(self.write)
        self.record(stamp, at)
        self.table.put(at, (key, value, stamp))
        self.write += 1
        return "miss" if entry is None else "hit"

    def entries(self):
        for cursor in range(self.write - 1, self.read - 1, -1):
            _, entry = self.live(cursor)
            if entry is not None:
                yield entry[:2]


def trace(operations, keys, delete_mask):
    rng = 12345
    for _ in range(operations):
        rng ^= (rng << 13) & MASK64
        rng ^= rng >> 7
        rng ^= (rng << 17) & MASK64
        a = rng % keys
        yield a * a // keys, ((rng >> 40) & delete_mask) == 0


def replay(layout, operations, capacity, keys, delete_mask):
    hits = {"hit": 0, "miss": 0, "removed": 0}
    for key, delete in trace(operations, keys, delete_mask):
        result = layout.step(key, delete, capacity)
        if result is not None:
            hits[result] += 1
    walk = total = count = 0
    for key, value in layout.entries():
        walk = (walk * 31 + key) & MASK64
        total += value
        count += 1
    return {**hits, "count": count, "walk": walk, "sum": total}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--operations", type=int, default=400_000)
    parser.add_argument("--capacity", type=int, help="Defaults to operations / 8.")
    parser.add_argument("--keys", type=int, help="Defaults to twice the capacity.")
    parser.add_argument("--delete-mask", type=int, default=15)
    parser.add_argument("--l1-kib", type=int, default=32)
    parser.add_argument("--l2-kib", type=int, default=1024)
    args = parser.parse_args()
    capacity = args.capacity if args.capacity is not None else args.operations // 8
    keys = args.keys if args.keys is not None else capacity * 2
    if min(args.operations, capacity, keys, args.l1_kib, args.l2_kib) < 1 or args.delete_mask < 0:
        parser.error("operations, capacity, keys, and cache sizes must be positive")

    results = {}
    for name in ("linked", "linear", "ring"):
        memory = Memory(args.l1_kib, args.l2_kib)
        table = Table(memory, capacity)
        layout = Linked(table) if name == "linked" else Packed(table, name == "ring")
        output = replay(layout, args.operations, capacity, keys, args.delete_mask)
        if name == "linked":
            expected = output
        elif output != expected:
            raise RuntimeError(f"{name} output differs from linked: {output} != {expected}")
        results[name] = memory.counts()
    print(json.dumps({
        "operations": args.operations, "capacity": capacity, "keys": keys,
        "delete_mask": args.delete_mask, "l1_kib": args.l1_kib, "l2_kib": args.l2_kib,
        "counting": "serialized field references including terminal walk",
        "output": expected, "layouts": results,
    }, indent=2))


if __name__ == "__main__":
    main()
