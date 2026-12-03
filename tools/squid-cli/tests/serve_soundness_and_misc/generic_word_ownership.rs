use super::helpers::*;

#[test]
fn generic_identities_preserve_concrete_aliases() {
    let source = r####"
type Choice [a, b] is data = $Left a | $Right b
const reconstruct = func candidate => return case candidate of
  $Left value => do:
    break $Left value
  $Right error => do:
    break $Right error
io const phantom = func (value: U32) => return case reconstruct ($Left value) of
  $Left result => result
  $Right _ => 0
io const retagged = func (value: U32) => return do:
  let candidate = $Left value
  let changed = case candidate of
    $Left payload => do:
      break $Right payload
    $Right payload => $Right payload
  break case changed of
    $Left payload => payload
    $Right payload => @u32.add payload 100
const holder = func () => return { identity: func x => return x, g: 4 }
const forward = func value => return (holder ()).identity value
io const integer = func (value: U32) => return forward value
io const fraction = func (value: F32) => return forward value
io const snapshot = func (seed: U32) => return forward (@array.fill 1024 seed)
io const alias = func (seed: U32) => return do:
  let kept = #[seed]
  for index in 0 .. 64:
    let original = @array.fill 1024 (@u32.add seed index)
    let aliased = forward original
    kept := forward aliased
  let final = forward kept
  break if @u32.lt 1023 (@array.length final) then @array.get final 1023 else 0
io const captured = func (seed: U32) => return do:
  let original = @array.fill 1024 seed
  let alias = forward original
  let read = func () => return if @u32.lt 1023 (@array.length alias) then @array.get alias 1023 else 0
  break read ()
"####;
    let (_project, mut retained) = new_session(source, no_prelude());
    let mut original: Option<Vec<u8>> = None;
    for _ in 0..2 {
        let result = update(&mut retained, source);
        if let Some(original) = &original {
            assert_eq!(result.wasm(), original);
        }
        original = Some(result.wasm().to_vec());
        let mut guest = guest(&result);
        assert_eq!(word(&mut guest, "integer", u32::MAX), u32::MAX);
        assert_eq!(call(&mut guest, "fraction", F32(2.5)), F32(2.5));
        assert_eq!(word(&mut guest, "phantom", 41), 41);
        assert_eq!(word(&mut guest, "retagged", 41), 141);
        assert_eq!(call(&mut guest, "snapshot", U32(41)), array([41; 1024]));
        for seed in [0, 41, 8192, 41] {
            assert_eq!(word(&mut guest, "alias", seed), seed + 63);
            assert_eq!(word(&mut guest, "captured", seed), seed);
        }
    }
}

#[test]
#[ignore = "Originally ignored for unconstrained generic lowering. The fixture still requires an index proof."]
fn unobserved_generic_identities_compile_without_concrete_type() {
    let mut guest = session_guest(
        r####"
type Choice [a, b] is data = $Left a | $Right b
io const changed = func (value: U32) => return do:
  let candidate = $Right #[value]
  let changed = case candidate of
    $Left missing => $Left missing
    $Right values => do:
      break $Right #[@u32.add values[0] 1]
  break case changed of
    $Left _ => 0
    $Right values => values[0]
const holder = func () => return { identity: func x => return x, unseen: func x => return x, g: 4 }
io const unobserved = func () => return (holder ()).g
"####,
        &no_prelude(),
    );
    assert_eq!(call(&mut guest, "unobserved", Unit), U32(4));
    assert_eq!(word(&mut guest, "changed", 41), 42);
}
