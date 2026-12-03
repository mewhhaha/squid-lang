use super::helpers::*;

#[test]
fn state_provider_reads_survive_owner_destruction_cancellation_and_callback_edits() {
    let source = r#"
type State a is effect = {get: Unit -> a, set: a -> Unit}
// A read shares what the state holds, so a function that hands it on copies it.
const selected = func () => return (State.get (Array U32) ()).copy
io const run = func (count: U32) => return do:
  let local = @effect.state (State.get (Array U32)) (State.set (Array U32)) #[7, 42]
  let (_, old) = do local:
    use value <- State.get (Array U32) ()
    use State.set (Array U32) #[90, 91]
    break value
  for index in 0..count:
    let pressure = @array.fill 8192 index
    if pressure[8191] != index:
      @panic "lost pressure"
  break old
io const failed = func (host: Array U32 -> Unit ! {Foreign}) => return do:
  let local = @effect.state (State.get (Array U32)) (State.set (Array U32)) #[7, 42]
  let (_, old) = do local:
    use value <- State.get (Array U32) ()
    use State.set (Array U32) #[90, 91]
    break value
  use host old
  break old.at 1
io const floating = func () => return do:
  let local = @effect.state (State.get F32) (State.set F32) (-0.0)
  let (_, value) = do local:
    break State.get F32 ()
  break value
"#;
    let callback = r#"
io const alternate = func (seed: U32) => return do:
  let local = @effect.provider (State.get (Array U32)) (func () => return #[seed + 1, 42])
  let result = do local:
    break selected ()
  break result
"#;
    let options = BuildOptions::default();
    let (project, mut client) = open_project([("main.sq", source)], options.clone());
    for (text, alternate) in [
        (source.to_owned(), false),
        (source.to_owned() + callback, true),
        (source.to_owned(), false),
    ] {
        let files = [("main.sq", text.as_str())];
        let built = overlay(&mut client, &files);
        let mut fresh = project.open("main.sq", options.clone()).unwrap();
        assert_eq!(built.wasm(), overlay(&mut fresh, &files).wasm());
        let mut guest = guest(&built);
        let mut warmed = None;
        for count in [8, 200, 8] {
            assert_eq!(call(&mut guest, "run", U32(count)), words([7, 42]));
            let current = memory_bytes(&guest, "squid:memory");
            let baseline = *warmed.get_or_insert(current);
            assert!(current <= baseline + 65536);
        }
        let F32(value) = call(&mut guest, "floating", Unit) else {
            panic!("expected F32")
        };
        assert_eq!(value.to_bits(), (-0.0f32).to_bits());
        if alternate {
            assert_eq!(call(&mut guest, "alternate", U32(9)), words([10, 42]));
        }
        let cause = "State field callback canceled";
        let result = guest.call_with_callback("failed", move |values| {
            assert_eq!(values, words([7, 42]));
            Err(GuestError::Runtime(cause.into()))
        });
        assert!(matches!(result, Err(GuestError::Runtime(message)) if message.contains(cause)));
        assert_eq!(call(&mut guest, "run", U32(8)), words([7, 42]));
    }
}
