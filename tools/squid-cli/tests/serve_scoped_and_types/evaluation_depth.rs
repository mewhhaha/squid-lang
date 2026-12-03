use super::helpers::*;

fn registry(size: u32, wanted: u32) -> String {
    let items = (0..size)
        .map(|i| i.to_string())
        .collect::<Vec<_>>()
        .join(", ");
    r####"const registry = #[${items}]
const contains = func (index: U32) => return func (wanted: U32) : Bool => return if index < registry.length then if registry[index] == wanted then true else contains (index + 1) wanted else false
const present: Bool = contains 0 ${wanted}
io const found = func () : Bool => return present
"####.replace("${items}",&items).replace("${wanted}",&wanted.to_string())
}

#[test]
fn constant_recursion_walks_long_tables_and_traps_runaway_calls() {
    let options = BuildOptions::default();
    let (temp, mut retained) = project(options.clone(), &[]);
    for (source, expected) in [
        (registry(600, 599), Some(true)),
        (registry(3000, 2999), Some(true)),
        (registry(3000, 3000), Some(false)),
        (
            r####"const forever = func (n: U32) : U32 => return forever (n + 1)
const value: U32 = forever 0
io const found = func () : U32 => return value
"####
                .into(),
            None,
        ),
        (registry(600, 599), Some(true)),
    ] {
        retained.update("main.sq", &source);
        let result = retained.build().unwrap();
        let mut fresh = temp.open("main.sq", options.clone()).unwrap();
        fresh.update("main.sq", source);
        assert_eq!(result.wasm(), fresh.build().unwrap().wasm());
        fresh.close().unwrap();
        let mut guest = instantiate(&result);
        if let Some(expected) = expected {
            check(&mut guest, "found", AbiValue::Unit, expected);
        } else {
            let error = guest.call("found", AbiValue::Unit).unwrap_err();
            assert!(
                error.to_string().contains("call depth exhausted"),
                "{error}"
            );
        }
    }
    retained.close().unwrap();
}
