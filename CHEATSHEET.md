# Squid cheatsheet

Use `squid guide` for a first program or `squid idioms` for recipes.
The inline forms below are syntax fragments. Each fenced Squid example
is a complete `main.sq` for `squid run main.sq`.

## Rules — read a module

- Put imports first. `import * as iter from "std/iter"` names a module.
- `func` defines a function. `pub` exposes a declaration in API docs.
  `io` exports a host entry point.
- Write `f x y` to apply two arguments. Group nested calls with parentheses.
- `=>` introduces the function body. Indent a suite and `return` a result.
- `let` binds a fresh name. `:=` rebinds it. `self` names the old target.
- Use `==` for equality and `and`, `or` and `not` for Boolean logic.
- Mark effectful calls with `use`. `let` and `:=` require pure expressions.
- `//` starts a comment. Names like `hit_count` denote values. Use `$Hit`
  for a constructor and `Hit` for a type.

```squid
func twice (n: U32): U32 => n + n

io main (): U32 => twice 21  // 42
```

## Types — choose a representation

- `()` is the value of `Unit`. `true` and `false` have type `Bool`.
- `U8`, `U16`, `U32` and `U64` are unsigned. `I8` through `I64` are signed.
  Write `42u32` or `-1i32` for an explicit width. Floats include `F32` and `F64`.
- `String` holds UTF-8 bytes. `Text` holds Unicode scalar values.
- `#[T]` is an array, `#[4; T]` has four elements and `#[1..; T]` is nonempty.
  `&[T]` is a read-only view. `&xs[1..3]` covers positions 1 and 2.
- `%[T]` is packed sequential storage. `~[T]` is a reversible sequence.
  `[T]` describes one traversal. See `squid idioms streams`.
- `(A, B)` is a pair. `A -> B` is a function. `own` marks a consuming input.
  `*T` is a frozen handle.

```squid
io main (): U32 =>  // 7
  let pair: #[2; U32] = #[3, 4]
  return pair[0] + pair[1]
```

## Control — branch, match and loop

`if cond then a else b` chooses a value. Use `if cond:` for statements.
Match constructors with `case` or use `let` with an exiting `else:`.
A range excludes its upper bound. `break` exits a loop and `continue`
starts its next iteration.

```squid
func first_even (xs: &[U32]): Maybe U32 =>
  for x in xs:
    if x % 2 == 0: return $Just x
  return $Nothing

io main (): U32 =>  // 6
  case first_even #[3u32, 6, 8] of
    $Just n => n
    $Nothing => 0
```

## Ownership and blocks

- Borrow to read. For a consuming call that returns the updated array,
  write `xs := append_one self`. Finish reading aliases before editing.
- `@copy rows` separates nested writable arrays, including repeated rows.
  A copied view still borrows. `@freeze` consumes a suitable owner.
- A `let` initializer can only read earlier bindings. In a nested `do:`
  or `region:`, edit a local copy and return it. Put a fixed length on
  the original or check the result's length before indexing it.
  See `squid idioms blocks`.

## Effects and parallel work

- `use x <- call` sequences a result. `use call` discards it.
  `if use call:`, `while use call:` and `case use call of` test one directly.
  Install a handler to supply operations. See `squid idioms effects`.
- `use x <~ call` defers independent work. The first demand resolves the
  batch. `use (x, y) <~ call` takes a result apart. Sequential execution is allowed. See `squid idioms batches`.
- `@spark` maps in order. `@par_spark` and `@par_reduce` require pure work
  and shareable captures. See `squid idioms parallel`.

## CLI — check, run and inspect

Save the first program from `squid guide` as `main.sq`.

```sh
squid check main.sq
squid run main.sq
squid build main.sq main.wasm
squid exports main.wasm
squid explain SPENT_VALUE
squid guide --list
squid idioms ownership
```

For the tour's `io main (limit: U32)`, run `squid run main.sq main 7`.
Use `squid build --help` for target options and `squid test --help` for
test selection. `squid guide --full` prints the language reference.
