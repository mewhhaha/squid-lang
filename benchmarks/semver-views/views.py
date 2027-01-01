"""A small, closed view language. Parse expressions as data, never evaluate them."""
import ast
from dataclasses import dataclass


@dataclass(frozen=True)
class Span:
    name: str
    rank: int


@dataclass(frozen=True)
class Fold:
    op: str
    sources: tuple[Span, ...]
    item: str
    body: "Fold | Span"


def parse(source):
    """Elaborate lexical generators to ordered, equally ranked spans and scalar folds."""
    def spans(node, scope):
        match node:
            case ast.Name(id=x) if x in scope and scope[x].rank > 0:
                yield scope[x]
            case ast.Call(func=ast.Name(id="chain"), args=[a, b], keywords=[]):
                yield from spans(a, scope)
                yield from spans(b, scope)
            case _:
                raise ValueError("expected a collection or chain of collections")

    def expression(node, scope, depth):
        match node:
            case ast.Call(func=ast.Name(id="test"), args=[ast.Name(id=x)], keywords=[]) if (
                    x in scope and scope[x].rank == 0):
                return scope[x]
            case ast.Call(func=ast.Name(id=op), keywords=[], args=[
                    ast.GeneratorExp(elt=body, generators=[
                        ast.comprehension(target=ast.Name(id=x), iter=items, ifs=[], is_async=0)
                    ])]) if op in ("any", "all", "any_or_empty") and x not in scope:
                inputs = tuple(spans(items, scope))
                rank = inputs[0].rank
                if any(s.rank != rank for s in inputs):
                    raise ValueError("incompatible ranks")
                item = Span(f"item{depth}", rank - 1)
                return Fold(op, inputs, item.name, expression(body, scope | {x: item}, depth + 1))
            case _:
                raise ValueError("expected test(element) or a bounded Boolean fold")

    if len(source) > 1024:
        raise ValueError("source too large")
    tree = ast.parse(source, mode="eval")
    return expression(tree.body, {x: Span(x, 2) for x in ("left", "right")}, 0)


def lower(source):
    """Specialize a consumer at each span. No producer callback or row-result array."""
    lines = []

    def emit(indent, text):
        if len(lines) >= 512:
            raise ValueError("expansion budget exceeded")
        lines.append("  " * indent + text)

    def visit(node, indent):
        if isinstance(node, Span):
            return f"accepts candidate {node.name}"
        result = f"answer{indent}"
        universal = node.op == "all"
        empty = node.op == "any_or_empty"
        seed = "true" if universal else "false"
        stop = "false" if universal else "true"
        emit(indent, f"let {result} = {seed}")
        for i, span in enumerate(node.sources):
            level = indent + int(i > 0)
            if i:
                emit(indent, f"if {result} == {seed}:")
            emit(level, f"for {node.item} in {span.name}:")
            value = visit(node.body, level + 1)
            condition = f"not ({value})" if universal else value
            emit(level + 1, f"if {condition}:")
            emit(level + 2, f"{result} := {stop}")
            emit(level + 2, "break")
        if empty:
            guard = " and ".join(f"{s.name}.length == 0" for s in node.sources)
            return f"(({guard}) or {result})"
        return result

    result = visit(parse(source), 1)
    emit(1, f"return {result}")
    return "\n".join(lines)
