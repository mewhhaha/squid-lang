use super::helpers::{JsonExt, build, guest, open, scalar};
use squid_cli::diag::JsonValue;
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::TempProject;

#[test]
fn typed_holes_report_source_details_and_preserve_revision() {
    let project = TempProject::new().unwrap();
    project
        .write(
            "main.sq",
            "import { next } from \"./library\"\nio const answer = func () => return next 41\n",
        )
        .unwrap();
    let library = project
        .write(
            "library.sq",
            "const next = func (value: U32) : U32 => return @u32.add value 1\n",
        )
        .unwrap();
    let mut client = open(&project, BuildOptions::default());
    let first = build(&mut client);
    let revision = client.revision();
    client.update(
        "library.sq",
        "// 雪\nconst next = func (value: U32) : U32 => return @hole\n",
    );
    let failed = client.build().unwrap();
    assert!(!failed.ok);
    assert_eq!(client.revision(), revision);
    let diagnostic = &failed.diagnostics[0];
    assert_eq!(diagnostic.code, "typed_hole");
    assert!(diagnostic.message.contains("expected: U32"));
    assert!(diagnostic.message.contains("value: U32"));
    assert_eq!(diagnostic.filename, library.to_str().unwrap());
    let hole = diagnostic.raw.at("details").at("hole");
    let nodes = hole.at("nodes").items();
    assert_eq!(nodes[hole.at("expected").index()].at("kind").text(), "u32");
    let binding = hole
        .at("scope")
        .items()
        .iter()
        .find(|item| item.at("name").text() == "value")
        .unwrap();
    assert_eq!(nodes[binding.at("type").index()].at("kind").text(), "u32");
    let utf16 = diagnostic.raw.at("utf16");
    assert_eq!(diagnostic.start - utf16.at("start").index(), 2);
    assert_eq!(diagnostic.end - utf16.at("end").index(), 2);
    client.revert("library.sq");
    let fixed = build(&mut client);
    assert_eq!(fixed.wasm(), first.wasm());
    assert_eq!(scalar(&mut guest(&fixed), "answer", ()), 42);
}

#[test]
fn typed_holes_expose_requirements_and_repeated_effect_rows() {
    let project = TempProject::new().unwrap();
    let mut client = open(&project, BuildOptions::default());
    let mut hole_for = |source: &str| -> JsonValue {
        client.update("main.sq", source);
        let result = client.build().unwrap();
        assert!(!result.ok);
        result.diagnostics[0].raw.at("details").at("hole").clone()
    };
    let hole = hole_for(
        r###"const incomplete: a -> a where { associated "add" a a a } = func value => return @hole
io const answer = 42
"###,
    );
    let expected = hole.at("expected");
    assert_eq!(
        hole.at("nodes").items()[expected.index()].at("kind").text(),
        "variable"
    );
    let enclosing = hole.at("enclosing");
    assert_eq!(enclosing.at("len").nat(), 1);
    let req = &hole.at("requirements").items()[enclosing.at("start").index()];
    assert_eq!(req.at("kind").text(), "dispatch");
    assert_eq!(req.at("name").text(), "add");
    assert_eq!(req.at("subject"), expected);
    assert_eq!(req.at("result"), expected);

    let hole = hole_for(
        r###"type Read a is effect = Unit -> a
const incomplete: Unit -> {value: U32} ! {Read U32, Read U32 | e} = @hole
io const answer = 42
"###,
    );
    let nodes = hole.at("nodes").items();
    let edges = hole.at("edges").items();
    let child =
        |node: &JsonValue, offset: usize| &edges[node.at("children").at("start").index() + offset];
    let function = &nodes[hole.at("expected").index()];
    let record = &nodes[child(function, 1).at("type").index()];
    assert_eq!(record.at("kind").text(), "record");
    let field = child(record, 0);
    assert_eq!(field.at("name").text(), "value");
    assert_eq!(nodes[field.at("type").index()].at("kind").text(), "u32");
    let row = &nodes[function.at("effects").index()];
    assert_eq!(row.at("children").at("len").nat(), 3);
    for i in 0..2 {
        let operation = &nodes[child(row, i).at("type").index()];
        assert_eq!(operation.at("name").text(), "Read");
        assert_eq!(
            nodes[child(operation, 0).at("type").index()]
                .at("kind")
                .text(),
            "u32"
        );
    }
    assert_eq!(
        nodes[child(row, 2).at("type").index()].at("kind").text(),
        "row_variable"
    );
}
