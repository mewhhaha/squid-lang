use super::helpers::*;
use std::fmt::Write as _;
use std::path::Path;

fn ink_sources(root: &Path) -> SourceFiles {
    let read = |name| std::fs::read_to_string(root.join(name)).unwrap();
    let render = read("render.sq")
        .replacen(r#"func set_fog (fog: Fog) -> (settings: own #[Settings]) : #[Settings] =>
  let row = settings[0]
  row.fog := fog
  settings[0] := row
  return settings"#, r#"func set_fog (fog: Fog) -> (settings: own #[Settings]) : #[Settings] =>
  if 0 < settings.length:
    let row = settings[0]
    row.fog := fog
    settings[0] := row
  return settings"#, 1)
        .replacen("  access.settings[0] := defaults", "  access.settings := self.replace 0 defaults", 1)
        .replacen("  let settings = access.settings[0]", "  let settings = access.settings.at 0", 1)
        .replacen(r#"  encoded[0] := from written
  for index in 0 .. written:
    let face = faces[index]
    let start = 1 + index * 5
    encoded[start] := face.normal.x
    encoded[start + 1] := face.normal.y
    encoded[start + 2] := face.normal.z
    encoded[start + 3] := face.distance
    encoded[start + 4] := from face.material"#, r#"  if 0 < encoded.length:
    encoded[0] := from written
  for index in 0 .. written:
    if index < faces.length:
      let face = faces[index]
      let start = 1 + index * 5
      let s1 = start + 1
      let s2 = start + 2
      let s3 = start + 3
      let s4 = start + 4
      if start < encoded.length and s1 < encoded.length and s2 < encoded.length and s3 < encoded.length and s4 < encoded.length:
        encoded[start] := face.normal.x
        encoded[s1] := face.normal.y
        encoded[s2] := face.normal.z
        encoded[s3] := face.distance
        encoded[s4] := from face.material"#, 1)
        .replacen("  access.settings[0].lighting := lighting", r#"  access.settings := do:
    let xs = self
    if 0 < xs.length:
      xs[0].lighting := lighting
    break xs"#, 1)
        .replacen(r#"  for index in below_insets .. access.insets.length:
    let cur = access.insets[index].after_sprites
    access.insets[index].after_sprites := if cur <= 4294967295 - below_sprites then cur + below_sprites else 4294967295"#, r#"  access.insets := do:
    let xs = self
    for index in below_insets .. xs.length:
      let cur = xs[index].after_sprites
      xs[index].after_sprites := if cur <= 4294967295 - below_sprites then cur + below_sprites else 4294967295
    break xs"#, 1)
        .replacen(
            "&access.probe_values[p.values.start..p.values.start + p.values.count]",
            "access.probe_values.view p.values.start (p.values.start + p.values.count)",
            1,
        );
    let app = read("app.sq")
        .replacen("control[1] != 0", "control.at 1 != 0", 1)
        .replacen(
            "control[1] := if on then 1 else 0",
            "control := self.replace 1 (if on then 1 else 0)",
            1,
        )
        .replacen("control[2] := 1", "control := self.replace 2 1", 1)
        .replacen("control[0] := 1", "control := self.replace 0 1", 1)
        .replacen("control[3] := 1", "control := self.replace 3 1", 1)
        .replacen("control[3] != 0", "control.at 3 != 0", 1)
        .replacen("control[3] := 0", "control := self.replace 3 0", 1)
        .replacen("control[0] != 0", "control.at 0 != 0", 1)
        .replacen("control[2] != 0", "control.at 2 != 0", 1)
        .replacen(
            "access.control[0] := 0",
            "access.control := self.replace 0 0",
            1,
        )
        .replacen(
            "access.control[0] := 1",
            "access.control := self.replace 0 1",
            1,
        )
        .replacen(
            "access.control[2] := 0",
            "access.control := self.replace 2 0",
            1,
        )
        .replacen(
            "access.wall[0] := $Wall {seconds: min policy.max_elapsed elapsed}",
            "access.wall := self.replace 0 ($Wall {seconds: min policy.max_elapsed elapsed})",
            1,
        );
    let clock = read("clock.sq")
        .replacen(
            "let remainder = values[2]",
            "let remainder = values.at 2",
            1,
        )
        .replacen("let current = owned[0]", "let current = owned.at 0", 1)
        .replace(
            "access.clock[0] := current",
            "access.clock := self.replace 0 current",
        );
    let color = read("color.sq")
        .replacen("return math.vec3 table.texels[at] table.texels[at + 1] table.texels[at + 2]", "return math.vec3 (table.texels.at at) (table.texels.at (at + 1)) (table.texels.at (at + 2))", 1);
    let lanes = read("lanes.sq")
        .replacen("return integer values[start] 65535 + integer values[start + 1] 65535 * 65536", "return integer (values.at start) 65535 + integer (values.at (start + 1)) 65535 * 65536", 1)
        .replacen("let count = integer values[start] most", "let count = integer (values.at start) most", 1)
        .replacen("items[index] := item", "items := self.replace index item", 1)
        .replacen("use require (values[index] == 0.0)", "use require (values.at index == 0.0)", 1)
        .replacen("copied[index] := values[start + index]", "copied := self.replace index (values.at (start + index))", 1)
        .replace("x: values[0],", "x: values.at 0,")
        .replace("y: values[1],", "y: values.at 1,")
        .replace("z: values[2],", "z: values.at 2,")
        .replace("w: values[3],", "w: values.at 3,");
    let codec = read("codec.sq")
        .replacen(
            "result[0] := U32.to_f32 (payload.length & 65535)",
            "result := self.replace 0 (U32.to_f32 (payload.length & 65535))",
            1,
        )
        .replacen(
            "result[1] := U32.to_f32 (payload.length >> 16)",
            "result := self.replace 1 (U32.to_f32 (payload.length >> 16))",
            1,
        )
        .replacen(
            "result[2 + i * 2] := U32.to_f32 (word & 65535)",
            "result := self.replace (2 + i * 2) (U32.to_f32 (word & 65535))",
            1,
        )
        .replacen(
            "result[3 + i * 2] := U32.to_f32 (word >> 16)",
            "result := self.replace (3 + i * 2) (U32.to_f32 (word >> 16))",
            1,
        )
        .replacen(
            "result[i] := F32.to_u32 lo | (F32.to_u32 hi << 16)",
            "result := self.replace i (F32.to_u32 lo | (F32.to_u32 hi << 16))",
            1,
        )
        .replacen("out[2] := count", "out := self.replace 2 count", 1)
        .replacen(
            "func inspect (descriptor: Descriptor) -> decode -> payload ->",
            "func inspect (descriptor: Descriptor) -> decode -> (payload: &[U32]) ->",
            1,
        )
        .replacen(
            "&descriptor.text[span.start..span.start + span.count]",
            "descriptor.text.view span.start (span.start + span.count)",
            1,
        )
        .replacen(
            "&descriptor.fields[variant.fields.start..variant.fields.start + variant.fields.count]",
            "descriptor.fields.view variant.fields.start (variant.fields.start + variant.fields.count)",
            1,
        )
        .replacen(
            "&payload[cursor + 2..cursor + 2 + width]",
            "payload.view (cursor + 2) (cursor + 2 + width)",
            1,
        );
    [
        ("render.sq", render),
        ("app.sq", app),
        ("clock.sq", clock),
        ("color.sq", color),
        ("lanes.sq", lanes),
        ("codec.sq", codec_index_reads(&codec)),
        ("math.sq", read("math.sq")),
        ("time.sq", read("time.sq")),
        ("transform.sq", read("transform.sq")),
    ]
    .into_iter()
    // Compile the checkout's sources with the current prelude constructors.
    .map(|(name, source)| (root.join(name), Some(source.replace("$Some", "$Just"))))
    .collect()
}

// The fixture rewrites simple indexed reads in the codec overlay. Slice
// expressions and nested indexing keep their original syntax.
fn codec_index_reads(source: &str) -> String {
    let mut output = String::new();
    let mut rest = source;
    while let Some(open) = rest.find('[') {
        let before = &rest[..open];
        let word_start = before
            .rfind(|c: char| !c.is_ascii_alphanumeric() && c != '_')
            .map_or(0, |i| i + 1);
        let name = &before[word_start..];
        if matches!(name, "values" | "payload" | "words")
            && let Some(close) =
                rest[open + 1..].find(|c| matches!(c, '[' | ']' | '\n' | '.' | ','))
            && close > 0
            && rest.as_bytes()[open + 1 + close] == b']'
        {
            output.push_str(&before[..word_start]);
            write!(
                output,
                "({name}.at ({}))",
                &rest[open + 1..open + 1 + close]
            )
            .unwrap();
            rest = &rest[open + close + 2..];
        } else {
            output.push_str(&rest[..=open]);
            rest = &rest[open + 1..];
        }
    }
    output + rest
}

const CALLERS: u32 = 4;
const PACKING: &str = r#"const pack = func (vectors: #[math.Vec4]) -> (draws: #[render.Draw]) -> (prefix: &[math.Vec4]): #[F32] => return do:
  let output: #[F32] = #[]
  output := @storage.push self (U32.to_f32 vectors.length)
  for value in vectors:
    output := @storage.push self value.x
    output := @storage.push self value.y
    output := @storage.push self value.z
    output := @storage.push self value.w
  output := @storage.push self (U32.to_f32 draws.length)
  for draw in draws:
    output := @storage.push self (U32.to_f32 draw.mesh)
    output := @storage.push self (U32.to_f32 draw.material)
    for lane in math.Mat4.lanes draw.matrix:
      output := @storage.push self lane
    case draw.parameters of
      $Nothing => do:
        output := @storage.push self 0.0
      $Just value => do:
        output := @storage.push self 1.0
        output := @storage.push self value.x
        output := @storage.push self value.y
        output := @storage.push self value.z
        output := @storage.push self value.w
    output := @storage.push self (U32.to_f32 draw.extra.count)
    for index in 0 .. draw.extra.count:
      let value = vectors.at (@u32.add draw.extra.start index)
      output := @storage.push self value.x
      output := @storage.push self value.y
      output := @storage.push self value.z
      output := @storage.push self value.w
  for value in prefix:
    output := @storage.push self value.x
    output := @storage.push self value.y
    output := @storage.push self value.z
    output := @storage.push self value.w
  return output
"#;
const STREAM: &str = r#"import * as render from "ink/render"
import * as math from "ink/math"
@PACKING@
io const stream = func (input: U32) => return do:
  let access = render.empty_frame ()
  access.vectors := @storage.push self (math.vec4 (-1.0) (-0.0) 10.0 11.0)
  access.vectors := @storage.push self (math.vec4 (-2.0) 12.0 13.0 14.0)
"#;
const OTHER_EXPORTS: &str = r#"  let prefix = access.vectors.view 0 2
  return pack access.vectors access.draws prefix
io const overlap = func (input: U32) => return do:
  let seed: #[math.Vec4] = #[math.vec4 (U32.to_f32 input) 1.0 2.0 (-0.0), math.vec4 3.0 4.0 5.0 6.0, math.vec4 7.0 8.0 9.0 10.0]
  let access = render.empty_frame ()
  let (_, access) = render.store_vectors (&seed[0..3]) access
  access := render.push_extra ($render.Draw {mesh: 1, material: 2, matrix: math.Mat4.identity, parameters: $Just (math.vec4 (-0.0) 0.0 2.0 3.0), extra: render.no_span}) (&seed[0..2]) self
  access := render.push_extra ($render.Draw {mesh: 3, material: 4, matrix: math.Mat4.identity, parameters: $Nothing, extra: render.no_span}) (&seed[1..3]) self
  let prefix = access.vectors.view 0 3
  return pack access.vectors access.draws prefix
io const self_rows = func (input: U32) => return do:
  let seed: #[math.Vec4] = #[math.vec4 (U32.to_f32 input) 1.0 2.0 (-0.0), math.vec4 3.0 4.0 5.0 6.0]
  let access = render.empty_frame ()
  access := render.push_extra ($render.Draw {mesh: 5, material: 6, matrix: math.Mat4.identity, parameters: $Nothing, extra: render.no_span}) (&seed[0..2]) self
  let snap1 = @copy access.draws
  for draw in snap1:
    let extra = @copy access.vectors
    access := render.push_extra draw (extra.view draw.extra.start (@u32.add draw.extra.start draw.extra.count)) self
  let snap2 = @copy access.draws
  for draw in snap2:
    let extra = @copy access.vectors
    access := render.push_extra draw (extra.view draw.extra.start (@u32.add draw.extra.start draw.extra.count)) self
  let prefix = access.vectors.view 0 2
  return pack access.vectors access.draws prefix
io const empty_after_freeze = func (input: U32) => return do:
  let access = render.empty_frame ()
  let empty: #[render.Draw] = #[]
  access := render.emit empty self
  let frozen_vectors = @freeze access.vectors
  let frozen_draws = @freeze access.draws
  return #[U32.to_f32 input, U32.to_f32 frozen_vectors.length, U32.to_f32 frozen_draws.length]
"#;

fn source(owned: bool) -> String {
    let mut source = STREAM.replace("@PACKING@", PACKING);
    for at in 0..CALLERS {
        let mesh = at + 1;
        let material = at + 11;
        let a = at + 1;
        let b = at + 3;
        let parameters = if at % 2 == 0 {
            format!("$Just (math.vec4 (U32.to_f32 input) {a}.0 (-0.0) (-1.0))")
        } else {
            "$Nothing".to_owned()
        };
        writeln!(source, "  let extra_{at}: #[math.Vec4] = #[math.vec4 (U32.to_f32 input) {a}.0 2.0 (-0.0), math.vec4 {b}.0 4.0 5.0 6.0]").unwrap();
        if owned {
            writeln!(source, "  access := render.push_extra ($render.Draw {{mesh: {mesh}, material: {material}, matrix: math.Mat4.identity, parameters: {parameters}, extra: render.no_span}}) (&extra_{at}[0..2]) self").unwrap();
        } else {
            writeln!(source, "  let (span_{at}, next_{at}) = render.store_vectors (&extra_{at}[0..2]) access\n  let rows_{at}: #[render.Draw] = #[$render.Draw {{mesh: {mesh}, material: {material}, matrix: math.Mat4.identity, parameters: {parameters}, extra: span_{at}}}]\n  access := render.emit rows_{at} next_{at}").unwrap();
        }
    }
    source + OTHER_EXPORTS
}

type Vector = [f32; 4];

#[derive(Clone, Copy)]
struct Draw {
    mesh: f32,
    material: f32,
    parameters: Option<Vector>,
    extra: [Vector; 2],
}

fn pack(vectors: &[Vector], draws: &[Draw], prefix: &[Vector]) -> Vec<f32> {
    let mut result = vec![vectors.len() as f32];
    result.extend(vectors.iter().flatten());
    result.push(draws.len() as f32);
    for draw in draws {
        result.extend([draw.mesh, draw.material]);
        result.extend([
            1., 0., 0., 0., 0., 1., 0., 0., 0., 0., 1., 0., 0., 0., 0., 1.,
        ]);
        if let Some(parameters) = draw.parameters {
            result.push(1.);
            result.extend(parameters);
        } else {
            result.push(0.);
        }
        result.push(draw.extra.len() as f32);
        result.extend(draw.extra.iter().flatten());
    }
    result.extend(prefix.iter().flatten());
    result
}

fn expected_stream(entry: &str, input: u32) -> Vec<f32> {
    let input = input as f32;
    let a = [input, 1., 2., -0.];
    let b = [3., 4., 5., 6.];
    match entry {
        "empty_after_freeze" => vec![input, 0., 0.],
        "overlap" => {
            let c = [7., 8., 9., 10.];
            pack(
                &[a, b, c, a, b, b, c],
                &[
                    Draw {
                        mesh: 1.,
                        material: 2.,
                        parameters: Some([-0., 0., 2., 3.]),
                        extra: [a, b],
                    },
                    Draw {
                        mesh: 3.,
                        material: 4.,
                        parameters: None,
                        extra: [b, c],
                    },
                ],
                &[a, b, c],
            )
        }
        "self_rows" => {
            let draw = Draw {
                mesh: 5.,
                material: 6.,
                parameters: None,
                extra: [a, b],
            };
            pack(&[a, b, a, b, a, b, a, b], &[draw; 4], &[a, b])
        }
        "stream" => {
            let prefix = [[-1., -0., 10., 11.], [-2., 12., 13., 14.]];
            let mut vectors = prefix.to_vec();
            let mut draws = Vec::new();
            for at in 0..CALLERS {
                let mesh = (at + 1) as f32;
                let extra = [[input, mesh, 2., -0.], [(at + 3) as f32, 4., 5., 6.]];
                vectors.extend(extra);
                draws.push(Draw {
                    mesh,
                    material: (at + 11) as f32,
                    extra,
                    parameters: (at % 2 == 0).then_some([input, mesh, -0., -1.]),
                });
            }
            pack(&vectors, &draws, &prefix)
        }
        _ => panic!("unexpected export {entry}"),
    }
}

fn check(owned: bool) {
    let root = repo_root().join("../ink/lib").canonicalize().unwrap();
    let project = TempProject::new().unwrap();
    let source = source(owned);
    let entry = project.write("main.sq", &source).unwrap();
    let mut files = ink_sources(&root);
    files.insert(entry.clone(), Some(source));
    let mut client = ProjectClient::open_with_timeout(
        squidc_bin(),
        entry,
        BuildOptions {
            aliases: [("ink/".into(), root)].into(),
            profile_backend: true,
            files,
            ..BuildOptions::default()
        },
        std::time::Duration::from_secs(10),
    )
    .unwrap();
    let mut guest = guest(&client.build().unwrap());
    for input in [0, 1, 17, 0] {
        for name in ["stream", "overlap", "self_rows", "empty_after_freeze"] {
            let expected: Vec<_> = expected_stream(name, input)
                .into_iter()
                .map(f32::to_bits)
                .collect();
            assert_eq!(
                float_bits(call(&mut guest, name, U32(input))),
                expected,
                "{name}({input})"
            );
        }
    }
}

#[test]
fn ink_owned_render_copies_preserve_full_streams_aliases_and_borrows() {
    check(true);
}

#[test]
fn ink_emit_copies_preserve_full_streams_aliases_and_borrows() {
    check(false);
}
