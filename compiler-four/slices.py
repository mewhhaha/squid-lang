"""Total parts of the parser and binder ports. Squid still owns the syntax tree,
performs all checked reads and controls early return, rollback and error emission.
"""
from graph import BIT, WORD, Graph
from lower import simplify
from streams import Observation, Stream, index, observe


def errors():
    """Input is one insertion batch. The boundary supplies the answer against
    the retained prefix for the first item. A skipped duplicate has the same
    start as the last retained item, so it is safe to advance on every tick.
    """
    g = Graph()
    with g.at("Findings.insert/errors"):
        start = g.input("start", WORD)
        first = g.delay(1, g.const(0, BIT))
        changed = g.op("not", g.op("eq", g.delay(0, start), start))
        report = g.choose(first, g.input("prefix_accepts", BIT), changed)
        return observe(g, dict(error=Observation.collect(Stream(report, start))))


def move_references():
    g = Graph()
    with g.at("Findings.insert/unclosed"):
        old, at, delta = (g.input(k, WORD) for k in ("old", "at", "delta"))
        moved = g.choose(g.op("lt", old, at), old, g.op("add", old, delta))
        return simplify(g.finish(dict(place=moved)))


def modifiers(allowed):
    """Only token nodes tick. Preserve the node handle as the diagnostic payload."""
    g = Graph()
    with g.at("check_modifiers"):
        key, node = g.input("keyword", WORD), g.input("node", WORD)
        ok = g.const(0, BIT)
        for tag in allowed:
            ok = g.op("or", ok, g.op("eq", key, g.const(tag)))
        errors = Stream(g.op("not", ok), node)
        return observe(g, dict(error=Observation.collect(errors)))


def probe():
    """One bounded linear-probe step. The parallel arrays retain their order.
    Use the same key stream when reading an entry and building its index.
    """
    g = Graph()
    with g.at("Tables/probe"):
        start, key, mask = (g.input(k, WORD) for k in ("first", "hash", "mask"))
        cursor = g.op("add", key, index(g))
        return simplify(g.finish(dict(slot=g.op("add", start, g.op("and", cursor, mask)))))


def candidate():
    g = Graph()
    with g.at("Tables/place"):
        item, want = g.input("item", WORD), g.input("want", WORD)
        hit = Stream(g.op("eq", item, want), g.input("position", WORD))
        return observe(g, dict(match=Observation.collect(hit)))
