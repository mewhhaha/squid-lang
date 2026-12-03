use super::helpers::{lanes, run};

#[test]
fn inline_results_preserve_distinct_nominal_instantiations() {
    let mut guest = run(r###"type Actor is data = $Actor U32
type Pose is data = $Pose U32
const consume = func ($Actor actor) -> ($Pose pose) => return @u32.add (@u32.mul actor 100) pose
io const answer = func (input: U32) => return do:
  let owner: Array U32 = #[input]
  let actors: Maybe Actor = if @u32.eq (@u32.bit_and input 1) 0 then $Nothing else $Some ($Actor (@u32.add owner[0] 1))
  let poses: Maybe Pose = if @u32.eq (@u32.bit_and input 2) 0 then $Nothing else $Some ($Pose (@u32.add owner[0] 2))
  let actor = Maybe.unwrap_or ($Actor 10) actors
  let pose = Maybe.unwrap_or ($Pose 20) poses
  let retained = Maybe.unwrap_or ($Actor 30) actors
  return #[consume actor pose, consume retained pose]
"###);
    for input in [0, 1, 2, 3, 100] {
        let actor = if input & 1 != 0 { input + 1 } else { 10 };
        let retained = if input & 1 != 0 { input + 1 } else { 30 };
        let pose = if input & 2 != 0 { input + 2 } else { 20 };
        assert_eq!(
            lanes(&mut guest, "answer", input),
            [actor * 100 + pose, retained * 100 + pose]
        );
    }
}
