"""Small-domain reference. This interpreter deliberately knows nothing about Gram matrices."""
from collections import defaultdict
from itertools import combinations, product
from math import comb


def group(items):
    result = defaultdict(int)
    for coefficient, label in items:
        result[label] += coefficient
    return {label: n for label, n in result.items() if n}


def project(p, indices):
    return group((n, tuple(table[i] for i in indices)) for table, n in p.items())


def defect(p):
    return (sum(p.values()) - 1) ** 2 + sum(n * (n - 1) for n in p.values())


def unpack(p):
    size = len(next(iter(p)))
    table = []
    for i in range(size):
        singleton = project(p, [i])
        if defect(singleton):
            raise ValueError("invalid pack")
        table.append(next(iter(singleton))[0])
    return tuple(table)


def total(p, size, k):
    if size ** k <= 4096:
        return sum(defect(project(p, calls)) for calls in product(range(size), repeat=k))
    # For long tuples the order and repetitions don't affect the defect.
    # Weight a set by the number of surjections onto it, by inclusion-exclusion.
    return sum(sum((-1) ** j * comb(r, j) * (r - j) ** k for j in range(r + 1))
               * sum(defect(project(p, keys)) for keys in combinations(range(size), r))
               for r in range(1, min(size, k) + 1))


def interpret(lines):
    (tags, slots), *rows, goal = lines
    size = len(tags) ** len(slots)
    if size > 16:
        raise ValueError("tiny domains only")
    assignments = list(product(range(len(tags)), repeat=len(slots)))
    definitions = []

    def evaluate(expr, args):
        match expr:
            case ["slot", i]:
                return args[i]
            case ["tag", i]:
                return i
            case ["if", equations, yes, no]:
                ok = all(evaluate(a, args) == evaluate(b, args) for a, b in equations)
                return evaluate(yes if ok else no, args)
            case _:
                raise ValueError("unsupported")

    def linear(terms):
        return group((scale * c, table) for scale, row in terms
                     for table, c in definitions[row].items())

    for row in rows:
        if row[0] == "pack":
            p = linear(row[1])
            if not p:
                raise ValueError("invalid pack")
            definitions.append({unpack(p): 1})
        elif row[0] == "linear":
            definitions.append(linear(row[1]))
        else:
            definitions.append({tuple(evaluate(row, x) for x in assignments): 1})
    return assignments, linear(goal[1])


def bound(client, origin, grade, aliases=None):
    """Conservative client bound for one origin. Includes both counterfactual arms."""
    if grade == "unlimited":
        return True
    limit = grade + 1

    def visit(node, env):
        match node:
            case ["read", name, _]:
                return int(env.get(name, name) == origin)
            case ["alias", name, old, body]:
                return visit(body, env | {name: env.get(old, old)})
            case ["then", *steps]:
                return min(limit, sum(visit(step, env) for step in steps))
            case ["if", guard, yes, no]:
                return min(limit, visit(guard, env) + max(visit(yes, env), visit(no, env)))
            case ["literal"]:
                return 0
            case _:
                return limit
    return visit(client, aliases or {}) <= grade
