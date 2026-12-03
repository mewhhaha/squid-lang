use super::helpers::*;

#[test]
fn loop_cleanup_preserves_temporary_owners_and_conditional_returns() {
    let entry = repo_root().join("compiler-goose/tests/fixtures/scoped-loop-cleanup.sq");
    let mut client = ProjectClient::open(
        &entry,
        BuildOptions {
            storage: storage(1024, 256, 256, 1024, 32),
            ..no_prelude()
        },
    )
    .unwrap();
    let mut guest = guest(&client.build().unwrap());
    assert_eq!(guest.abi().unwrap().version, 8);
    // Thousands of temporary arrays cannot accumulate in the 1 KiB lane.
    for count in [0u32, 1, 2, 17, 4096, 17] {
        let scalar = 7 + (1..count).step_by(2).map(|i| 3 * i + 3).sum::<u32>();
        assert_eq!(call(&mut guest, "scalar", U32(count)), U32(scalar));
        assert_eq!(
            call(&mut guest, "forever", U32(count)),
            U32((count / 2).pow(2))
        );
        assert_eq!(
            call(&mut guest, "temporary", U32(count)),
            U32(3 * count * count.saturating_sub(1) / 2 + count + 7)
        );
        let expected = if count == 0 {
            words([99])
        } else {
            words([count - 1, count])
        };
        for name in ["conditional", "conditional_scratch"] {
            assert_eq!(call(&mut guest, name, U32(count)), expected);
        }
    }
    runtime_trap(&mut guest, "bounds", U32(2));
    assert_eq!(call(&mut guest, "bounds", U32(1)), U32(42));
    assert_eq!(call(&mut guest, "temporary", U32(4096)), U32(25163783));
    for value in [0, 17, 4096] {
        assert_eq!(
            call(&mut guest, "grow_rhs", U32(value)),
            words([value + 10, value + 1])
        );
        assert_eq!(
            call(&mut guest, "sibling_rhs", U32(value)),
            words([value, value + 1])
        );
    }
    runtime_trap(&mut guest, "checked_order", U32(1));
    assert!(runtime_trap(&mut guest, "checked_order_trap", U32(1)).contains("unreachable"));
    assert!(runtime_trap(&mut guest, "checked_order_trap", U32(0)).contains("divide by zero"));
    assert_eq!(call(&mut guest, "checked_order", U32(0)), words([42, 1]));

    client.update(
        &entry,
        std::fs::read_to_string(&entry).unwrap()
            + r#"
const shrink_rhs = func (rows: Array U32): U32 => return do:
  rows := @storage.truncate self 0
  return 42
io const invalid = func (): U32 => return do:
  let rows: Array U32 = #[1]
  let alias = rows
  rows[0] := shrink_rhs alias
  return rows[0]
"#,
    );
    client
        .build()
        .unwrap()
        .assert_fails_with_code("aliased_update");
}

#[test]
fn method_push_preserves_caller_temporary_stack_reclamation() {
    let mut guest = guest(&session(
        r#"
type Boxed = { a: U32, b: U32, c: U32, d: U32, e: U32, view: &[U32] }
func make_row (base: &[U32]) -> (i: U32): Boxed =>
  return { a: i, b: i + 1, c: i + 2, d: i + 3, e: i + 4, view: base }
io main (count: U32): U32 =>
  let backing: #[U32] = #[10, 20, 30, 40]
  let view = &backing[0..backing.length]
  let out: #[Boxed] = #[]
  for i in 0 .. count:
    out := self.push (make_row view i)
  let total = 0
  for row in out:
    let rv = row.view
    if 0 < rv.length:
      total := self + row.a + rv[0]
  return total
"#,
        &BuildOptions {
            storage: storage(2048, 65536, 256, 1024, 64),
            ..BuildOptions::default()
        },
    ));
    assert_eq!(
        call(&mut guest, "main", U32(256)),
        U32(256 * 255 / 2 + 256 * 10)
    );
}
