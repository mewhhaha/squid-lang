"""Restricted, ordered equations from #333. Parse the example as data only."""
import ast

from graph import BIT, BYTE, Graph, Invalid, Wire
from streams import Observation, Stream, index, observe

PROGRAM = """b = prev(byte)
a = prev(b)
z = prev(a)
first = prev(false, true)

lf = b == 10
cr = b == 13 and not (byte == 10)
unicode = (z == 0xe2 and a == 0x80) and (b == 0xa8 or b == 0xa9)
newline = lf or (cr or unicode)

lines = when(first or newline, index())
stops = when(newline, index())

starts = collect(lines)
count = length(lines)
rank = collect(when(true, size_so_far(stops)))
everyOther = collect(alternate(lines))
breaks = collect(stops)
"""
OUTPUTS = ("starts", "count", "rank", "everyOther", "breaks")


def parse(text, outputs=None, *, source="scanner", history=True):
    try:
        program = ast.parse(text, source)
    except SyntaxError as e:
        raise Invalid(f"{source}:{e.lineno}:{e.offset}: {e.msg}") from None
    g = Graph()
    values = {"byte": g.input("byte", BYTE), "false": g.const(0, BIT), "true": g.const(1, BIT)}
    observations = {}
    offset = None

    def literal(node, width):
        if width == BIT and isinstance(node, ast.Name) and node.id in ("true", "false"):
            return int(node.id == "true")
        g.require(width != BIT and isinstance(node, ast.Constant) and type(node.value) is int,
                  "expected a literal of the declared shape")
        return node.value

    def expr(node, kind=Wire):
        value = expression(node)
        g.require(isinstance(value, kind), f"expected {kind.__name__}")
        return value

    def expression(node):
        nonlocal offset
        match node:
            case ast.Name(id=name):
                g.require(name in values, f"unbound wire {name}")
                return values[name]
            case ast.UnaryOp(op=ast.Not(), operand=x):
                return g.op("not", expr(x))
            case ast.BoolOp(op=op, values=[first, *rest]):
                value = expr(first)
                g.require(value.width == BIT, "Boolean operands required")
                for operand in rest:
                    value = g.op("and" if isinstance(op, ast.And) else "or", value, expr(operand))
                return value
            case ast.Compare(left=x, ops=[ast.Eq()], comparators=[y]):
                value = expr(x)
                return g.op("eq", value, g.const(literal(y, value.width), value.width))
            case ast.Call(func=ast.Name(id=name), args=args, keywords=[]):
                match name, args:
                    case "prev", [x] | [x, _]:
                        value = expr(x)
                        return g.delay(0 if len(args) == 1 else literal(args[1], value.width), value)
                    case "index", []:
                        if offset is None:
                            offset = index(g)
                        return offset
                    case "when", [clock, item]:
                        return Stream(expr(clock), expr(item))
                    case "alternate", [s]:
                        return expr(s, Stream).alternate()
                    case "size_so_far", [s]:
                        return expr(s, Stream).size_so_far()
        g.require(False, "unsupported expression")

    for statement in program.body:
        with g.at(f"{source}:{statement.lineno}:{statement.col_offset + 1}"):
            match statement:
                case ast.Assign(targets=[ast.Name(id=name)], value=value):
                    g.require(name not in values and name not in observations, f"duplicate definition {name}")
                    match value:
                        case ast.Call(func=ast.Name(id=("length" | "collect") as op), args=[s], keywords=[]):
                            observations[name] = op, expr(s, Stream)
                        case _:
                            values[name] = expression(value)
                case _:
                    g.require(False, "expected one equation")

    selected = {}
    for name in observations if outputs is None else dict.fromkeys(outputs):
        if name not in observations:
            raise Invalid(f"{source}: unknown observation {name}")
        op, stream = observations[name]
        with g.at(f"{source}/{name}"):
            selected[name] = Observation.length(stream) if op == "length" else Observation.collect(stream)
    return observe(g, selected, history=history)


def scanner(outputs=OUTPUTS, *, payload="index", initial=True, history=True):
    """Vary the payload or remove the first event for erasure controls."""
    data = {"index": "index()", "byte": "byte", "prev": "prev(byte)", "true": "true"}[payload]
    clock = "first or newline" if initial else "newline"
    text = PROGRAM.replace("when(first or newline, index())", f"when({clock}, {data})")
    return parse(text, outputs, history=history)
