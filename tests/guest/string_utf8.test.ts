import * as assert from "node:assert/strict";
import { compileAndRun, compileExpectedFailure } from "./compile_helpers.ts";

const stdRoot = new URL("../../std", import.meta.url).pathname;

Deno.test("UTF-8 String default literals, contextual Text interop, pattern matching, and StrDomain widening", async () => {
  const source = `
import * as text from "std/text"
import * as string from "std/string"

type Method = "GET" | "POST" | "DELETE"

func classify_str (s: String): U32 =>
  case s of
    "GET" => 10
    "café" => 20
    "🚀" => 30
    _ => 99

func classify_text (t: Text): U32 =>
  case t of
    "GET" => 100
    "café" => 200
    _ => 999

func parse_method_str (s: String): Maybe Method => @domain.check s
func parse_method_text (t: Text): Maybe Method => @domain.check t

func pick_method (write: Bool) =>
  if write then "POST" else "GET"

io run (_: Unit): #[U32] =>
  // 1. Unconstrained "..." defaults to UTF-8 String (#[U8])
  let s = "café"
  let s_len = s.length
  let s_bytes_ok = s.as_bytes.length == 5 and s.as_bytes[3] == 0xc3u8 and s.as_bytes[4] == 0xa9u8

  // 2. Contextual "..." unifies with Text (#[U32])
  let t: Text = "café"
  let t_len = t.length
  let idx_scalar = "café"[3]
  let at_scalar = "café".at 3
  let loop_sum: U32 = 0
  for ch in "AB":
    loop_sum := self + ch
  let deferred_arr = #["a", "b"]
  let joined_text = text.join "," deferred_arr

  // 3. String pattern matching & Text pattern matching
  let m1 = classify_str "GET" + classify_str "café" + classify_str "🚀" + classify_str "other"
  let m2 = classify_text "GET" + classify_text "café" + classify_text "other"

  // 4. StrDomain widens to BOTH String and Text, and @domain.check works on both
  let d = pick_method true
  let ds: String = d
  let dt: Text = d
  let d_ok = ds == "POST" and d.to_string == "POST" and text.equal d.to_text "POST" and dt.length == 4 and "POST" == d
  let c1: U32 = case parse_method_str "DELETE" of
    $Some "DELETE" => 1
    _ => 0
  let c2: U32 = case parse_method_text "GET" of
    $Some "GET" => 1
    _ => 0
  let c3: U32 = case parse_method_str "NOPE" of
    $Nothing => 1
    _ => 0

  // 5. Deferred StrDomain coerced through polymorphic $Some works for both Maybe String and Maybe Text
  let ms: Maybe String = $Some (pick_method false)
  let mt: Maybe Text = $Some (pick_method true)
  let ms_ok = case ms of
    $Some x => x == "GET"
    $Nothing => false
  let mt_ok = case mt of
    $Some x => text.equal x "POST"
    $Nothing => false
  let poly_ok = ms_ok and mt_ok

  // 6. String ownership in arrays & structs
  let list: #[String] = #["one", "two", "three"]
  let list_ok = list.length == 3 and string.join "-" list == "one-two-three"

  return #[
    s_len,
    t_len,
    if s_bytes_ok then 1 else 0,
    idx_scalar,
    at_scalar,
    loop_sum,
    joined_text.length,
    m1,
    m2,
    if d_ok and c1 == 1 and c2 == 1 and c3 == 1 and poly_ok and list_ok then 1 else 0,
  ]
`;

  await compileAndRun(source, (guest) => {
    const out = Array.from(guest.call("run", null) as Uint32Array);
    assert.deepEqual(out, [5, 4, 1, 0xe9, 0xe9, 131, 3, 159, 1299, 1]);
  }, { stdRoot });
});

Deno.test("@[derive(Eq, Hash, Ord, Codec)] works seamlessly on structs and sums with String fields", async () => {
  const source = `
import { Eq } from "std/equality"
import { Hash } from "std/hash"
import { Ord } from "std/ord"
import { Codec } from "std/codec"

@[derive(Eq, Hash, Ord, Codec)]
type Entry is data = $Entry { key: String, tag: U32 }

@[derive(Eq, Hash, Ord, Codec)]
type Msg is data = $Ping | $Say String

io run (_: Unit): #[U32] =>
  let a = $Entry { key: "alpha", tag: 1 }
  let b = $Entry { key: "beta", tag: 1 }
  let a2 = $Entry { key: "alpha", tag: 1 }

  let eq_ok = Eq.eq a a2 and not (Eq.eq a b)
  let hash_ok = Hash.hash a == Hash.hash a2
  let ord_ok = (Ord.cmp a b).is_less and (Ord.cmp b a).is_greater

  let enc = Codec.encode a
  let dec: Maybe Entry = Codec.decode enc
  let codec_ok = case dec of
    $Some v => Eq.eq v a
    $Nothing => false

  let m1 = $Say "héllo🚀"
  let menc = Codec.encode m1
  let mdec: Maybe Msg = Codec.decode menc
  let sum_ok = case mdec of
    $Some v => Eq.eq v m1
    $Nothing => false

  return #[
    if eq_ok then 1 else 0,
    if hash_ok then 1 else 0,
    if ord_ok then 1 else 0,
    if codec_ok then 1 else 0,
    if sum_ok then 1 else 0,
  ]
`;

  await compileAndRun(source, (guest) => {
    const out = Array.from(guest.call("run", null) as Uint32Array);
    assert.deepEqual(out, [1, 1, 1, 1, 1]);
  }, { stdRoot });
});

Deno.test("String opacity prevents bypassing UTF-8 validation via $String constructor", async () => {
  await compileExpectedFailure(
    `io bad (_: Unit): U32 =>
  let s = $String #[0xffu8]
  return s.length`,
    "unknown_value",
  );
});
