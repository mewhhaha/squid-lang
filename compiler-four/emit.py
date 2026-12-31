"""Lower total, bounded equations to ordinary Squid. The owner and I/O protocol
are handled by the existing compiler, including for SIMD and Boolean targets.
"""
from graph import BIT, BYTE, TREE, WORD, F, Decline
from lower import bits, reduce_tree
from equations import scanner


def indent(lines, spaces=2):
    return [" " * spaces + line for line in lines]


def constant(x, width):
    if width == TREE:
        return "0u32" if x is F else "1u32"
    if width == BIT:
        return "true" if x else "false"
    return f"{x}u{width}"


def expression(n, args, is_zero=False):
    a = args[0]
    if n.op == "case":
        test = a if n.width != TREE else f"{a} != 0u32"
        if n.width == BIT and args[1:] == ["false", "true"]:
            return f"not {a}"
        return f"if {test} then {args[1]} else {args[2]}"
    if n.op == "mask":
        return f"(({n.data}u64 >> ({a} & 63u32).to_u64) & 1u64) != 0u64"
    b = args[1]
    if n.op == "pair":
        # The only constructor produced by bits() is true.
        return "1u32"
    if n.op == "D":
        # Only used on reduce_tree(bits(...)). P(0,0) is one. All other
        # pairs are temporary alternatives of a Boolean choice. Its tag
        # selects construction or projection without another case operator.
        if is_zero:
            return f"1u32 | ({b} << 1u32) | ({args[2]} << 2u32)"
        return f"({a} >> ({b} + 1u32)) & 1u32"
    ops = dict(eq="==", lt="<", add="+", sub="-", shl="<<", shr=">>", xor="^",
               **{"and": "and" if n.width == BIT else "&", "or": "or" if n.width == BIT else "|"})
    if n.op not in ops:
        raise Decline(n.op)
    return f"{a} {ops[n.op]} {b}"


class Step:
    """Inputs and outputs are typed Squid expressions. All registers commit last."""
    def __init__(self, plan, inputs, target="words", prefix="f", seeds=None):
        def name(i):
            return prefix + str(numbers[i])

        if any(plan.nodes[i].width == TREE for i in plan.order):
            raise Decline("a fixed product is required for native code")
        if target not in ("words", "bits", "three", "two"):
            raise Decline(target)
        widths = {k: plan.nodes[i].width for k, i in plan.outputs.items()}
        ports = {plan.nodes[i].data: plan.nodes[i].width for i in plan.order if plan.nodes[i].op == "port"}
        if target != "words":
            if any(w not in (BIT, BYTE, WORD) for w in ports.values()):
                raise Decline("bit input wider than U32")
            if seeds:
                raise Decline("dynamic initial values on a bit plan")
            plan = reduce_tree(bits(plan), "four" if target == "bits" else target)
        self.plan = plan
        self.init, self.body, self.advance = [], [], []
        numbers = {i: k for k, i in enumerate(plan.order)}
        self.registers = {i: name(i) for i in plan.delays}
        values, zeros = {}, set()
        for i in plan.order:
            n = plan.nodes[i]
            w = n.width
            if n.op in ("past", "delay"):
                seed = (seeds or {}).get(i, constant(n.data, w))
                if n.op == "past" and n.args == (i,):
                    zeros.add(i)
                self.init.append(f"let {name(i)} = {seed}")
                values[i] = name(i)
            elif n.op in ("leaf", "const"):
                values[i] = constant(n.data, w)
            elif n.op == "port":
                if target == "words":
                    values[i] = inputs[n.data]
                else:
                    field, ix = n.data.rsplit(".", 1)
                    x = inputs[field]
                    e = f"(if {x} then 1u32 else 0u32)" if ports[field] == BIT else x
                    if ports[field] not in (BIT, WORD):
                        e = f"({x}).to_u32"
                    self.body.append(f"let {name(i)} = ({e} >> {ix}u32) & 1u32")
                    values[i] = name(i)
            else:
                value = expression(n, [values[j] for j in n.args], n.args[0] in zeros)
                self.body.append(f"let {name(i)} = {value}")
                values[i] = name(i)

        # A successor may itself be an old register. Snapshot such reads
        # before the first write, including swaps and histories of length > 1.
        for i in plan.delays:
            j, = plan.nodes[i].args
            if i == j:
                continue
            expr = values[j]
            if plan.nodes[j].op in ("delay", "past"):
                expr = name(i) + "_next"
                self.body.append(f"let {expr} = {values[j]}")
            self.advance.append(f"{name(i)} := {expr}")

        self.out = {}
        for k, width in widths.items():
            if target == "words":
                self.out[k] = values[plan.outputs[k]]
            elif width == BIT:
                self.out[k] = values[plan.outputs[k + ".0"]] + " != 0u32"
            elif width == WORD:
                self.out[k] = " | ".join(f"({values[plan.outputs[f'{k}.{j}']]} << {j}u32)" for j in range(width))
            else:
                raise Decline("use Boolean and U32 outputs on a bit target")


def scalar(output, target, *, initial=True, payload="index"):
    p = scanner([output], history=target != "bytes", initial=initial, payload=payload)
    step = Step(p, dict(byte="current"), "words" if target == "bytes" else target)
    count = output == "count"
    result = "let result = 0u32" if count else "let result: #[U32] = #[]"
    value = step.out[output]
    if count:
        write = f"result := {value}"
    else:
        write = f"if {step.out[output + '.present']}: result := self.push ({value})"
    loop = ["let current = text.get pos |> Maybe.unwrap_or 0u8", *step.body, write,
            "if pos == text.length: break", *step.advance, "pos := self + 1"]
    return [result, "let pos = 0u32", *step.init, "for ever:", *indent(loop)]


def shuffle(lag, previous, current):
    indices = bytes(range(16 - lag, 32 - lag))
    lo, hi = (int.from_bytes(indices[i:i + 8], "little") for i in (0, 8))
    return f"simd.u8_shuffle (0x{lo:016x}u64, 0x{hi:016x}u64) {previous} {current}"


def vector(output, buffered, *, initial=True):
    """Vectorize the clock, then specialize the observer. The input is a
    borrowed view. Only complete windows are loaded. The sentinel always
    belongs to the scalar tail, including on an exact multiple of 16.
    """
    if output not in ("count", "starts", "breaks"):
        raise Decline("this observer has running feedback")
    first = output != "breaks" and initial
    p = scanner(["breaks"], history=False).live(["breaks.present"])
    if output == "count":
        result = f"let result = {int(first)}u32"
        emit = ["result := self + hits.count_ones"]
        single = "result := self + 1"
    else:
        result = "let result: #[U32] = " + ("#[0]" if first else "#[]")
        emit = ["while hits != 0:", "  result := self.push (pos + hits.trailing_zeros)",
                "  hits := self & (self - 1)"]
        single = "result := self.push pos"
    # The zero history cannot match any separator at t=0. Seed the
    # observation once. Removing first must actually change the program.
    prologue = [result, "let pos = 0u32"]
    if not buffered:
        prologue.append("let previous = simd.u8_splat 0u8")
    main = ["let chunk = simd.load_u8x16 pos text"]
    values, seeds, distance = {}, {}, {}
    for i in p.order:
        n = p.nodes[i]
        key = f"v{i}"
        args = [values.get(j) for j in n.args]
        if n.op == "port" and n.width == BYTE:
            values[i], distance[i] = "chunk", 0
            continue
        if n.op == "delay" and n.width == BYTE and n.data == 0 and n.args[0] in distance:
            lag = distance[i] = distance[n.args[0]] + 1
            if lag > 16:
                raise Decline("more than one previous block")
            if buffered:
                head = shuffle(lag, "(simd.u8_splat 0u8)", "chunk")
                expr = f"if pos == 0 then {head} else simd.load_u8x16 (pos - {lag}) text"
                seeds[i] = f"text.get (pos - {lag}) |> Maybe.unwrap_or 0u8"
            else:
                expr = shuffle(lag, "previous", "chunk")
                seeds[i] = f"simd.u8_extract {16 - lag} previous"
        elif n.op == "const":
            values[i] = constant(n.data, n.width)
            continue
        elif n.op == "eq" and n.args[0] in distance and p.nodes[n.args[1]].op == "const":
            expr = f"simd.u8_eq {args[0]} (simd.u8_splat {args[1]})"
        elif n.op in ("and", "or"):
            expr = f"simd.u8_{n.op} {args[0]} {args[1]}"
        elif n.op == "case" and args[1:] == ["false", "true"]:
            expr = f"simd.u8_not {args[0]}"
        else:
            raise Decline(f"non-vectorizable clock at {n.span}")
        values[i] = key
        main.append(f"let {key} = {expr}")
    main.append("let hits = simd.u8_bitmask " + values[p.outputs["breaks.present"]])
    main.extend(emit)
    if not buffered:
        main.append("previous := chunk")
    main.append("pos := self + 16")
    tail = Step(p, dict(byte="current"), seeds=seeds)
    rest = ["let current = text.get pos |> Maybe.unwrap_or 0u8", *tail.body,
            f"if {tail.out['breaks.present']}: {single}", "if pos == text.length: break",
            *tail.advance, "pos := self + 1"]
    return [*prologue, "while text.length - pos >= 16:", *indent(main), *tail.init, "for ever:", *indent(rest)]


def scan_body(output, target, *, initial=True, payload="index"):
    if target in ("streaming", "buffered"):
        try:
            if output == "starts" and payload != "index":
                raise Decline("positions require the index payload")
            return vector(output, target == "buffered", initial=initial)
        except Decline:
            target = "words"
    return scalar(output, target, initial=initial, payload=payload)


def entry(output, target, **options):
    """Every generated entry uses the same Squid array packet as the control."""
    result = "U32" if output == "count" else "#[U32]"
    body = scan_body(output, target, **options)
    output = "every_other" if output == "everyOther" else output
    return "\n".join([f"func scan_{output} (text: &[U8]): {result} =>",
                      *indent(body + ["return result"]), "",
                      f"io {output} (input: #[U8]): {result} => scan_{output} &input[..]", ""])
