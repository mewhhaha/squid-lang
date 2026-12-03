use super::helpers::*;

#[test]
fn shape_only_member_calls_retain_method_edits_empty_elements_and_captures() {
    let project = TempProject::new().unwrap();
    let library = std::fs::read_to_string(std_root().join("prelude.sq")).unwrap();
    let prelude = project.write("prelude.sq", &library).unwrap();
    let options = BuildOptions {
        prelude: Some(prelude),
        ..BuildOptions::default()
    };
    let mut client = project.open("main.sq", options.clone()).unwrap();
    for (sibling, body, count) in [
        (1, "@array.length values", Some(2)),
        (2, "@array.length values", Some(2)),
        (3, "@u32.add 1 (@array.length values)", Some(3)),
        (4, "missing_name", None),
        (5, "@array.length values", Some(2)),
    ] {
        let prelude = format!(
            "{library}\nconst Array.measure: Array a -> U32 = func values => return {body}\n"
        );
        let source = r#"
const make = func (seed: U32): {holes: Array U32, callback: U32 -> U32} => return {holes: #[], callback: func value => return @u32.add seed value}
const rows = #[make 11, make 22]
const measured = do:
  let total = 0
  for index in 0..8:
    total := @u32.add total rows.measure
  break total
io const answer = measured
io const callback = func (value: U32) => return rows[0].callback value
io const sibling = @SIBLING@
"#.replace("@SIBLING@", &sibling.to_string());
        let files = [
            ("prelude.sq", prelude.as_str()),
            ("main.sq", source.as_str()),
        ];
        let mut fresh = project.open("main.sq", options.clone()).unwrap();
        let expected = overlay(&mut fresh, &files);
        let actual = overlay(&mut client, &files);
        assert_same_build(&actual, &expected);
        assert_eq!(actual.ok, count.is_some());
        if let Some(count) = count {
            let mut guest = guest(&actual);
            assert_eq!(guest.read_constant("answer").unwrap(), U32(count * 8));
            assert_eq!(call(&mut guest, "callback", U32(31)), U32(42));
            assert_eq!(guest.read_constant("sibling").unwrap(), U32(sibling));
        }
    }
}

#[test]
fn member_receipts_preserve_sibling_method_input_and_failed_edits() {
    let project = TempProject::new().unwrap();
    let library = std::fs::read_to_string(std_root().join("prelude.sq")).unwrap();
    let prelude = project
        .write(
            "prelude.sq",
            format!("{library}\nconst Array.count = func values => return @array.length values\n"),
        )
        .unwrap();
    let options = BuildOptions {
        prelude: Some(prelude),
        ..BuildOptions::default()
    };
    let mut client = project.open("main.sq", options.clone()).unwrap();
    let mut expression = "@array.length values".to_owned();
    for _ in 0..80 {
        expression = format!("@u32.add 0 ({expression})");
    }
    for (sibling, body, input, answer) in [
        ("1", expression.as_str(), "#[]", Some(0)),
        ("2", &expression, "#[]", Some(0)),
        ("2", "@u32.add 1 (@array.length values)", "#[]", Some(1)),
        ("2", &expression, "#[#[]]", Some(1)),
        ("missing_name", &expression, "#[]", None),
        ("2", &expression, "#[]", Some(0)),
    ] {
        let source = r#"const Array.count = func values => return @BODY@
io const warm: U32 = #[].count
io const result: U32 = @INPUT@.count
io const sibling = @SIBLING@
"#
        .replace("@BODY@", body)
        .replace("@INPUT@", input)
        .replace("@SIBLING@", sibling);
        let (method, caller) = source.split_once('\n').unwrap();
        let prelude = format!("{library}\n{method}\n");
        let files = [("main.sq", caller), ("prelude.sq", prelude.as_str())];
        let mut fresh = project.open("main.sq", options.clone()).unwrap();
        let ordinary = overlay(&mut fresh, &files);
        let retained = overlay(&mut client, &files);
        assert_same_build(&retained, &ordinary);
        assert_eq!(retained.ok, answer.is_some());
        if let Some(answer) = answer {
            assert_eq!(
                guest(&retained).read_constant("result").unwrap(),
                U32(answer)
            );
        }
    }
}
