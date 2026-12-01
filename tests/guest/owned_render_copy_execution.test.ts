import { strict as assert } from "node:assert";
import { resolve } from "node:path";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";
import {
  expectedRenderStream,
  ownedRenderSource,
} from "./owned_render_copy_fixture.ts";

async function loadInkSources(
  inkRoot: string,
): Promise<Record<string, string>> {
  const read = (name: string) => Deno.readTextFile(resolve(inkRoot, name));
  const renderSource = (await read("render.sq"))
    .replace(
      `func set_fog (fog: Fog) -> (settings: own #[Settings]) : #[Settings] =>
  let row = settings[0]
  row.fog := fog
  settings[0] := row
  return settings`,
      `func set_fog (fog: Fog) -> (settings: own #[Settings]) : #[Settings] =>
  if 0 < settings.length:
    let row = settings[0]
    row.fog := fog
    settings[0] := row
  return settings`,
    )
    .replace(
      "  access.settings[0] := defaults",
      "  access.settings := self.replace 0 defaults",
    )
    .replace(
      "  let settings = access.settings[0]",
      "  let settings = access.settings.at 0",
    )
    .replace(
      `  encoded[0] := from written
  for index in 0 .. written:
    let face = faces[index]
    let start = 1 + index * 5
    encoded[start] := face.normal.x
    encoded[start + 1] := face.normal.y
    encoded[start + 2] := face.normal.z
    encoded[start + 3] := face.distance
    encoded[start + 4] := from face.material`,
      `  if 0 < encoded.length:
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
        encoded[s4] := from face.material`,
    )
    .replace(
      "  access.settings[0].lighting := lighting",
      `  access.settings := do:
    let xs = self
    if 0 < xs.length:
      xs[0].lighting := lighting
    break xs`,
    )
    .replace(
      `  for index in below_insets .. access.insets.length:
    let cur = access.insets[index].after_sprites
    access.insets[index].after_sprites := if cur <= 4294967295 - below_sprites then cur + below_sprites else 4294967295`,
      `  access.insets := do:
    let xs = self
    for index in below_insets .. xs.length:
      let cur = xs[index].after_sprites
      xs[index].after_sprites := if cur <= 4294967295 - below_sprites then cur + below_sprites else 4294967295
    break xs`,
    );
  const appSource = (await read("app.sq"))
    .replace("control[1] != 0", "control.at 1 != 0")
    .replace(
      "control[1] := if on then 1 else 0",
      "control := self.replace 1 (if on then 1 else 0)",
    )
    .replace("control[2] := 1", "control := self.replace 2 1")
    .replace("control[0] := 1", "control := self.replace 0 1")
    .replace("control[3] := 1", "control := self.replace 3 1")
    .replace("control[3] != 0", "control.at 3 != 0")
    .replace("control[3] := 0", "control := self.replace 3 0")
    .replace("control[0] != 0", "control.at 0 != 0")
    .replace("control[2] != 0", "control.at 2 != 0")
    .replace("access.control[0] := 0", "access.control := self.replace 0 0")
    .replace("access.control[0] := 1", "access.control := self.replace 0 1")
    .replace("access.control[2] := 0", "access.control := self.replace 2 0")
    .replace(
      "access.wall[0] := $Wall {seconds: min policy.max_elapsed elapsed}",
      "access.wall := self.replace 0 ($Wall {seconds: min policy.max_elapsed elapsed})",
    );
  const clockSource = (await read("clock.sq"))
    .replace("let remainder = values[2]", "let remainder = values.at 2")
    .replace("let current = owned[0]", "let current = owned.at 0")
    .replaceAll(
      "access.clock[0] := current",
      "access.clock := self.replace 0 current",
    );
  const colorSource = (await read("color.sq")).replace(
    "return math.vec3 table.texels[at] table.texels[at + 1] table.texels[at + 2]",
    "return math.vec3 (table.texels.at at) (table.texels.at (at + 1)) (table.texels.at (at + 2))",
  );
  const lanesSource = (await read("lanes.sq"))
    .replace(
      "return integer values[start] 65535 + integer values[start + 1] 65535 * 65536",
      "return integer (values.at start) 65535 + integer (values.at (start + 1)) 65535 * 65536",
    )
    .replace(
      "let count = integer values[start] most",
      "let count = integer (values.at start) most",
    )
    .replace("items[index] := item", "items := self.replace index item")
    .replace(
      "use require (values[index] == 0.0)",
      "use require (values.at index == 0.0)",
    )
    .replace(
      "copied[index] := values[start + index]",
      "copied := self.replace index (values.at (start + index))",
    )
    .replaceAll("x: values[0],", "x: values.at 0,")
    .replaceAll("y: values[1],", "y: values.at 1,")
    .replaceAll("z: values[2],", "z: values.at 2,")
    .replaceAll("w: values[3],", "w: values.at 3,");
  const codecSource = (await read("codec.sq"))
    .replace(
      "result[0] := U32.to_f32 (payload.length & 65535)",
      "result := self.replace 0 (U32.to_f32 (payload.length & 65535))",
    )
    .replace(
      "result[1] := U32.to_f32 (payload.length >> 16)",
      "result := self.replace 1 (U32.to_f32 (payload.length >> 16))",
    )
    .replace(
      "result[2 + i * 2] := U32.to_f32 (word & 65535)",
      "result := self.replace (2 + i * 2) (U32.to_f32 (word & 65535))",
    )
    .replace(
      "result[3 + i * 2] := U32.to_f32 (word >> 16)",
      "result := self.replace (3 + i * 2) (U32.to_f32 (word >> 16))",
    )
    .replace(
      "result[i] := F32.to_u32 lo | (F32.to_u32 hi << 16)",
      "result := self.replace i (F32.to_u32 lo | (F32.to_u32 hi << 16))",
    )
    .replace("out[2] := count", "out := self.replace 2 count")
    .replace(
      "func inspect (descriptor: Descriptor) -> decode -> payload ->",
      "func inspect (descriptor: Descriptor) -> decode -> (payload: &[U32]) ->",
    )
    .replace(
      /\b(values|payload|words)\[([^\[\]\n.,]+)\]/g,
      "($1.at ($2))",
    );
  return {
    [resolve(inkRoot, "render.sq")]: renderSource,
    [resolve(inkRoot, "app.sq")]: appSource,
    [resolve(inkRoot, "clock.sq")]: clockSource,
    [resolve(inkRoot, "color.sq")]: colorSource,
    [resolve(inkRoot, "lanes.sq")]: lanesSource,
    [resolve(inkRoot, "codec.sq")]: codecSource,
  };
}

for (const operation of ["owned", "emit"] as const) {
  {
    Deno.test(`original Ink render copies preserve full streams aliases and prefix borrows (${operation})`, async () => {
      const root = resolve(new URL("../..", import.meta.url).pathname);
      const inkRoot = resolve(root, "../ink/lib");
      const directory = await Deno.makeTempDir();
      let compiler;
      let guest;
      try {
        const entry = resolve(directory, "main.sq");
        compiler = await createZigProjectCompiler({
          executable: Deno.args[0],
          entry,
          imports: { "ink/": inkRoot },
          stdRoot: resolve(root, "std"),
          prelude: resolve(root, "std/prelude.sq"),
          profileBackend: true,
          startupTimeoutMs: 5000,
        });
        const inkSources = await loadInkSources(inkRoot);
        const source = ownedRenderSource(4, operation).replace(
          "let value = vectors[@u32.add draw.extra.start index]",
          "let value = vectors.at (@u32.add draw.extra.start index)",
        );
        const result = await compiler.build({
          sources: { ...inkSources, [entry]: source },
          signal: AbortSignal.timeout(10000),
        });
        assert(result.success, JSON.stringify(result));
        for (const asynchronous of [false, true]) {
          guest = await instantiateGuest(result.bytes, { asynchronous });
          try {
            for (const input of [0, 1, 17, 0]) {
              for (
                const name of [
                  "stream",
                  "overlap",
                  "self_rows",
                  "empty_after_freeze",
                ]
              ) {
                let actual;
                if (asynchronous) {
                  actual = await guest.callAsync(name, input);
                } else actual = guest.call(name, input);
                assert.deepEqual(
                  actual,
                  expectedRenderStream(name, 4, input, operation),
                );
              }
            }
          } finally {
            guest.dispose();
            guest = undefined;
          }
        }
      } finally {
        guest?.dispose();
        await compiler?.dispose();
        await Deno.remove(directory, { recursive: true });
      }
    });
  }
}
