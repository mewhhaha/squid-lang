use super::helpers::{build, guest, lanes, logged_callback, no_prelude, open, session, words};
use squid_cli::test_harness::{AbiValue, TempProject};

const SOURCE: &str = r###"
const integer = func (index: U32) => return do:
  let shifted = @u32.add index 17
  let wrapped = @u32.mul shifted 4294967295
  break @u32.add wrapped 1
const floating = func (index: U32) => return do:
  let value = @u32.to_f32 index
  let scaled = @f32.mul value 16777216.0
  let rounded = @f32.add scaled 1.0
  break @f32.sub rounded scaled
io const integers = func (count: U32) => return @array.generate count integer
io const floats = func (count: U32) => return @array.generate count floating
io const divide = func (count: U32) => return @array.generate count (func index => return do:
  let divisor = @u32.sub 4 index
  break @u32.div 12 divisor)
io const shared = func (count: U32) => return do:
  let original = @array.generate count integer
  let saved = @storage.copy original
  let last = @u32.sub count 1
  if @u32.lt 0 (@array.length original) and @u32.lt 0 (@array.length saved) and @u32.lt last (@array.length saved):
    original[0] := 99
    break #[saved[0], original[0], saved[last]]
  break #[]
io const effectful = func (host: U32 -> U32 ! {Foreign}) => return do:
  let values = @array.fill 9 0
  for index in 0..(@array.length values):
    use value <- host index
    let next = @u32.add value 1
    values[index] := next
  break values
"###;

#[test]
fn numeric_helpers_preserve_tails_aliases_and_scalar_fallbacks() {
    let mut guest = guest(&session(SOURCE, &no_prelude()));
    for count in [0, 1, 2, 3, 4, 5, 7, 8, 9, 31, 63, 65, 257, 4099] {
        assert_eq!(
            lanes(&mut guest, "integers", count),
            (0..count)
                .map(|i| 0u32.wrapping_sub(i + 16))
                .collect::<Vec<_>>()
        );
        assert_eq!(
            lanes(&mut guest, "floats", count),
            (0..count)
                .map(|i| {
                    let scaled = i as f32 * 16777216.0;
                    ((scaled + 1.0) - scaled).to_bits()
                })
                .collect::<Vec<_>>()
        );
        if count != 0 {
            assert_eq!(
                lanes(&mut guest, "shared", count),
                [0u32.wrapping_sub(16), 99, 0u32.wrapping_sub(count + 15)]
            );
        }
    }
    assert_eq!(lanes(&mut guest, "divide", 4), [3, 4, 6, 12]);
    guest.call_expect_trap("divide", AbiValue::U32(5));
    let (result, seen) = logged_callback(&mut guest, "effectful", |arg| arg);
    assert_eq!(words(result.unwrap()), (1..=9).collect::<Vec<_>>());
    assert_eq!(seen, (0..9).map(AbiValue::U32).collect::<Vec<_>>());
}

#[test]
fn numeric_helper_admission_revalidates_retained_edits() {
    let project = TempProject::new().unwrap();
    let changed = SOURCE.replace(
        "@u32.mul shifted 4294967295",
        "@u32.div 12 (@u32.sub 4 index)",
    );
    let mut retained = open(&project, no_prelude());
    for source in [SOURCE, &changed, SOURCE] {
        retained.update("main.sq", source);
        let result = build(&mut retained);
        let mut fresh = open(&project, no_prelude());
        fresh.update("main.sq", source);
        assert_eq!(result.wasm(), build(&mut fresh).wasm());
        let mut guest = guest(&result);
        if source == changed {
            assert_eq!(lanes(&mut guest, "integers", 4), [4, 5, 7, 13]);
            guest.call_expect_trap("integers", AbiValue::U32(5));
        } else {
            assert_eq!(
                lanes(&mut guest, "integers", 5),
                [4294967280, 4294967279, 4294967278, 4294967277, 4294967276]
            );
        }
    }
}
