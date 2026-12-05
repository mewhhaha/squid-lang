use super::helpers::*;

#[test]
fn planned_borrows_retain_view_ref_and_link_witnesses() {
    let mut guest = overlay_guest(
        r####"const view_value = func (values: &[U32]) => return values.at 0
const ref_value = func (value: Ref U32) => return @storage.load value
const link_value = func (value: Link U32) => return @storage.load value
const read = func (rows: Array U32) -> (links: Array U32) -> (index: U32) => return
  @u32.add (view_value (rows.view 0 2)) (@u32.add (if 1 < rows.length then ref_value (@storage.at rows 1) else 0) (if index < links.length then link_value (@storage.link links index) else 0))
io const answer = func (input: U32) => return do:
  let first: Array U32 = #[@u32.add input 10, @u32.add input 20, @u32.add input 30]
  let second: Array U32 = #[@u32.add input 110, @u32.add input 120, @u32.add input 130]
  let links: Array U32 = #[@u32.add input 30, @u32.add input 130]
  return @u32.add (read first links 0) (read second links 1)
"####,
        &Default::default(),
        30,
    );
    for input in [0, 1, 100] {
        assert_eq!(word(&mut guest, "answer", input), input * 6 + 420);
    }
}
