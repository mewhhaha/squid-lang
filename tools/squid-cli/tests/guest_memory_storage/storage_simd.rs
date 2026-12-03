use super::helpers::{reject, run, words};
use squid_cli::test_harness::AbiValue::{U32, Unit};

#[test]
fn simd_masks_selection_and_floating_bits() {
    let mut guest = run(r#"
const broadcast = func values -> lane => return @simd.u32x4.broadcast values lane
io const answer = func () => return do:
  let owner: Array U32 = #[]
  let floats = @simd.u32x4.from_bits (0x80000000, 0x7FC00000, 0x3F800000, 0x40800000)
  let limits = (0.0, 3.0, 2.0, 4.0)
  let mask = @simd.f32x4.lt floats limits
  let selected = @simd.f32x4.select mask (floats, limits)
  let (a, b, c, d) = @simd.f32x4.bits selected
  let (e, f, g, h) = @simd.f32x4.bits (@simd.f32x4.min floats limits)
  let (i, j, k, l) = @simd.u32x4.shuffle (7, 0, 5, 2) ((1, 2, 3, 4), (5, 6, 7, 8))
  let (m, n, o, p) = @simd.u32x4.swizzle (3, 2, 1, 0) (10, 20, 30, 40)
  let (q, _, _, _) = broadcast (10, 20, 30, 40) 0
  let (_, _, _, r) = broadcast (10, 20, 30, 40) 3
  let signed = @simd.u32x4.to_f32_signed (0xFFFFFFFF, 0x80000000, 0, 42)
  let (s, t, u, v) = @simd.f32x4.to_u32_signed signed
  let any = @simd.u32x4.any_true mask
  let all = @simd.u32x4.all_true mask
  return #[a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q,r,s,t,u,v,if any then 1 else 0,if all then 1 else 0]
"#);
    assert_eq!(
        guest.call("answer", Unit).unwrap(),
        words([
            0, 0x40400000, 0x3f800000, 0x40800000, 0, 0x40400000, 0x3f800000, 0x40800000, 8, 1, 6,
            3, 40, 30, 20, 10, 10, 40, 0xffffffff, 0x80000000, 0, 42, 1, 0,
        ])
    );
}

#[test]
fn simd_stores_check_the_span_and_write_only_to_copy() {
    let mut guest = run(r#"
const words = #[11,22,33,44,55,66]
io const write = func (index: U32) => return do:
  let owner: Array U32 = #[]
  let changed = @simd.store (@storage.copy words) index (9,8,7,6)
  return changed[0]
io const read = func () => return do:
  let (a,b,c,d) = @simd.load words 1
  return #[words[0],a,b,c,d,words[5]]
"#);
    let unchanged = words([11, 22, 33, 44, 55, 66]);
    guest.call_expect_trap("write", U32(3));
    assert_eq!(guest.call("read", Unit).unwrap(), unchanged);
    guest.call_expect_trap("write", U32(u32::MAX));
    assert_eq!(guest.call("write", U32(1)).unwrap(), U32(11));
    assert_eq!(guest.call("read", Unit).unwrap(), unchanged);
}

#[test]
#[ignore = "Literal SIMD lane selector semantics are pending"]
fn scalar_references_cannot_supply_literal_simd_selectors() {
    for selector in ["lane", "@storage.load place"] {
        reject(
            &format!(
                r#"
const broadcast = func values -> selector => return @simd.u32x4.broadcast values selector
io const answer = func () => return do:
  let lane = 0
  let place = @storage.ref lane
  let (chosen, _, _, _) = broadcast (10,20,30,40) ({selector})
  return chosen
"#
            ),
            "simd_lane_literal",
        );
    }
}
