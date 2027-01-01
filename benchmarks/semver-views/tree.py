"""Cross-check the serialized traversal with the actual #336 tree evaluators."""
from itertools import product


def check():
    from graph import Graph, F, T
    from lower import evaluator

    g = Graph()
    nil = g.leaf()
    yes = g.pair(nil, nil)
    started = g.delay(F, yes)
    pending = g.state(F)
    rows = g.choose(started, pending, g.input("rows"))
    # List of lists. A present false element is (Ø, tail), distinct from Ø.
    row = g.case(rows, nil, lambda head, tail: head)
    rest = g.case(rows, nil, lambda head, tail: tail)
    g.drive(pending, g.case(row, nil, lambda x, xs: g.choose(x, g.pair(xs, rest), rest)))
    done = g.choose(rows, g.choose(row, nil, yes), yes)
    hit = g.choose(rows, g.choose(row, nil, yes), g.choose(started, nil, yes))
    plan = g.finish({"done": done, "hit": hit})

    def stack(items):
        result = F
        for item in reversed(items):
            result = item, result
        return result

    samples = [bits for n in range(4) for bits in product([False, True], repeat=n)]
    machines = [evaluator(plan, target) for target in ("four", "three", "two")]
    cases = 0
    for size in range(4):
        for groups in product(samples, repeat=size):
            cases += 1
            tree = stack([stack([T if x else F for x in row]) for row in groups])
            steps = 1
            for group in groups:
                steps += group.index(False) + 1 if False in group else len(group)
                if all(group):
                    break
            expected = not groups or any(map(all, groups))
            for machine in machines:
                machine.reset()
                for tick in range(steps):
                    out = machine.tick({"rows": tree if tick == 0 else F})
                    assert bool(out["done"]) == (tick == steps - 1), (groups, tick)
                assert bool(out["hit"]) == expected, groups
    return cases
