use super::helpers::*;

fn check_width(width: u32) {
    let (first, last, fields, returned) = if width == 600 {
        let fields = (0..8)
            .map(|group| {
                let children = (0..75)
                    .map(|i| format!("f{i}: @u32.add input {},", group * 75 + i))
                    .collect::<String>();
                format!("g{group}: {{{children}}},")
            })
            .collect::<String>();
        ("g0.f0", "g7.f74", fields, String::from("row"))
    } else {
        let fields = (0..width)
            .map(|i| format!("f{i}: @u32.add input {i},"))
            .collect::<String>();
        let unchanged = (0..width - 1)
            .map(|i| format!("f{i}: row.f{i}"))
            .collect::<Vec<_>>()
            .join(", ");
        (
            "f0",
            "f7",
            fields,
            format!("if @u32.eq flag 0 then row else {{{unchanged}, f7: @u32.add row.f0 1000}}"),
        )
    };
    let source = r####"type Tick is effect = { bump: Unit -> Unit }
const carry = func row -> (flag: U32) => return do:
  use Tick.bump ()
  return ${returned}
io const answer = func (input: U32): Array U32 => return do:
  let effects = 0
  let original = {${fields}}
  handler h_tick: Tick =>
    bump () => effects := @u32.add self 1
  let (first, second, current) = @handle h_tick (func () =>
    use f <- carry original 0
    use s <- carry original 1
    let cur = original
    for step in 0 .. 3:
      use c <- carry cur (@u32.rem input 2)
      cur := c
    return (f, s, cur)
  )
  return #[first.${first}, first.${last}, second.${last}, current.${last}, effects]
"####
        .replace("${returned}", &returned)
        .replace("${fields}", &fields)
        .replace("${first}", first)
        .replace("${last}", last);
    let mut guest = overlay_guest(&source, &no_prelude(), 10);
    for input in [0_u32, 1, 8, 17, u32::MAX - 1, u32::MAX, 0] {
        let original = input.wrapping_add(width - 1);
        let changed = if width == 8 {
            input.wrapping_add(1000)
        } else {
            original
        };
        let current = if input % 2 == 0 { original } else { changed };
        assert_eq!(
            call(&mut guest, "answer", U32(input)),
            array([input, original, changed, current, 5])
        );
    }
}

#[test]
fn eight_word_result_aliases() {
    check_width(8);
}

#[test]
fn six_hundred_word_result_aliases() {
    check_width(600);
}
