"""Replay the captured Gdev graph under five interface publication policies."""

import heapq
import json
from functools import cache
from pathlib import Path
from statistics import median


def rows(filename):
    with Path(__file__).with_name(filename).open() as source:
        for line in source:
            yield json.loads(line)


def schedule(graph, costs, *, workers=8, early=(), overrides=None):
    """Simulate nonpreemptive jobs, with one publication event per import."""
    pending = {unit: len(deps) for unit, deps in graph.items()}
    consumers = {unit: [] for unit in graph}
    for target, deps in graph.items():
        for unit in deps:
            headers, published, _ = costs[unit - 1]
            delay = headers if unit in early else published
            if overrides:
                delay = overrides.get((unit, target), delay)
            consumers[unit].append((target, delay))

    @cache
    def remaining(unit):
        longest = costs[unit - 1][2]
        for target, delay in consumers[unit]:
            longest = max(longest, delay + remaining(target))
        return longest

    ready = [(-remaining(unit), unit) for unit in graph if not pending[unit]]
    heapq.heapify(ready)
    events = []
    now = started = 0
    while ready or events:
        if ready and workers:
            _, unit = heapq.heappop(ready)
            started += 1
            workers -= 1
            heapq.heappush(events, (now + costs[unit - 1][2], 0))
            for target, delay in consumers[unit]:
                heapq.heappush(events, (now + delay, target))
        else:
            now, target = heapq.heappop(events)
            if target == 0:
                workers += 1
            else:
                pending[target] -= 1
                if pending[target] == 0:
                    heapq.heappush(ready, (-remaining(target), target))
    assert started == len(graph)
    return round(now / 1e6, 4)


def main():
    modules = list(rows("graph.jsonl"))
    graph = {r["id"]: r["imports"] for r in modules}
    ids = {r["path"]: r["id"] for r in modules}
    salt = ids["gdev/src/world/salt.sq"]
    cannon = ids["gdev/src/buildings/cannon.sq"]
    interaction = ids["gdev/src/player/interaction.sq"]
    stages = {(r["trial"], r["i"]): r for r in rows("stages.jsonl")}
    schedules = []
    for row in rows("costs.jsonl"):
        stage = stages[row["trial"], row["i"]]
        costs = row["costsNs"]
        overrides = {
            (salt, cannon): stage["saltMs"][2] * 1e6,
            (salt, interaction): stage["saltMs"][3] * 1e6,
        }
        result = [
            schedule(graph, costs),
            schedule(graph, costs, workers=12),
            schedule(graph, costs, overrides=overrides),
            schedule(graph, costs, early={salt}),
            schedule(graph, costs, early=graph),
        ]
        assert result == stage["replayMs"]
        schedules.append(result)

    policies = json.loads(Path(__file__).with_name("metadata.json").read_text())["replayMs"]
    for policy, times in zip(policies, zip(*schedules), strict=True):
        reduction = median(100 * (1 - t / r[0]) for t, r in zip(times, schedules))
        print(f"{policy:12} {median(times):6.1f} ms  {reduction:5.1f}% reduction")


if __name__ == "__main__":
    main()
