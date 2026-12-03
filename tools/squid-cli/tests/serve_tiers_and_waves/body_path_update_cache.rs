use super::helpers::{guest, lanes, no_prelude, open};
use squid_cli::test_harness::{AbiValue, TempProject};

fn source(seed: &str, prefix: &str, point: &str) -> String {
    let spine = (0..16).fold("seed".to_string(), |spine, _| {
        format!("@u32.add ({spine}) 0")
    });
    r###"${prefix}type Point is data = $Point ${point}
type Bucket is data = $Bucket { points: Array Point }
const seed = ${seed}
const update = func (index: U32) : Array U32 => return do:
  let bucket = $Bucket { points: #[$Point { y: #[10], x: ${spine} }, $Point { y: #[20], x: ${spine} }] }
  bucket.points := do:
    let pts = self
    if @u32.lt index (@array.length pts):
      pts[index].y := do:
        let ys = self
        if @u32.lt 0 (@array.length ys):
          ys[0] := @u32.add self seed
        break ys
      break pts
    @panic "out of bounds"
  let pts = bucket.points
  if @u32.lt index (@array.length pts):
    let ys = pts[index].y
    if @u32.lt 0 (@array.length ys):
      break #[ys[0], ys[0]]
  @panic "out of bounds"
const replace = func (own values) => return func index => return func value => return do:
  if @u32.lt index (@array.length values):
    values[index] := value
  break values
io const run = func (index: U32) : Array U32 => return update index
io const replaced = func (value: U32) : Array U32 => return replace #[seed, 41] 1 value
"###.replace("${prefix}", prefix).replace("${point}", point)
        .replace("${seed}", seed).replace("${spine}", &spine)
}

#[test]
fn receipts_preserve_selector_order_and_alias_writes() {
    let project = TempProject::new().unwrap();
    let mut retained = open(&project, no_prelude());
    let prefix = "const earlier = func (value: F32) => return @f32.add value 1.0\n";
    let point = "{ x: U32, y: Array U32 }";
    for (text, seed) in [
        (source("2", "", point), Some(2)),
        (source("2", prefix, point), Some(2)),
        (source("3", prefix, point), Some(3)),
        (source("missing_name", "", point), None),
        (source("3", prefix, "{ y: Array U32, x: U32 }"), Some(3)),
        (source("2", "", point), Some(2)),
    ] {
        let mut fresh = open(&project, no_prelude());
        fresh.update("main.sq", &text);
        retained.update("main.sq", text);
        let ordinary = fresh.build().unwrap();
        let result = retained.build().unwrap();
        assert_eq!(result.ok, ordinary.ok);
        if let Some(seed) = seed {
            assert_eq!(result.wasm(), ordinary.wasm());
            let mut guest = guest(&result);
            for _ in 0..2 {
                for call in 0..64 {
                    let index = call % 2;
                    let after = (index + 1) * 10 + seed;
                    assert_eq!(lanes(&mut guest, "run", index), [after, after]);
                    assert_eq!(lanes(&mut guest, "replaced", call), [seed, call]);
                }
            }
            guest.call_expect_trap("run", AbiValue::U32(2));
            assert_eq!(lanes(&mut guest, "run", 1), [20 + seed, 20 + seed]);
        } else {
            assert!(!result.ok && result.wasm.is_none());
            assert_eq!(
                result
                    .diagnostics
                    .iter()
                    .map(|d| &d.raw)
                    .collect::<Vec<_>>(),
                ordinary
                    .diagnostics
                    .iter()
                    .map(|d| &d.raw)
                    .collect::<Vec<_>>()
            );
        }
    }
}
