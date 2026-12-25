in vec3 at;
in vec3 local;
in vec3 facing;
in vec3 face_local;
in vec2 skin;
in vec4 colour;
flat in uvec4 made;
in vec4 now;
in vec4 before;

uniform sampler2D grain;  // tarmac: slant, tone, height
uniform sampler2D soil;   // earth and grass, the same way
uniform sampler2D clouds; // four soft noises
uniform sampler2D twig;
uniform sampler2D letters;
uniform sampler2D signs;
uniform sampler2D tree_tint;
uniform sampler2D tree_face;
uniform sampler2D chart;
uniform vec4 coat;   // the car's colour; w: how hard it brakes
uniform vec4 badge;  // the car's second colour; w: its number

#ifdef SHADOW
#define CUT_ONLY
#elif defined(MIRROR)
layout(location = 0) out vec4 light;
uniform samplerCube heaven;
#else
layout(location = 0) out vec4 out_tint;   // colour, and how open it is
layout(location = 1) out vec4 out_face;   // folded normal, roughness, stuff
layout(location = 2) out vec2 out_drift;
#endif

struct Skin { vec3 tint; float open; vec3 n; float rough; float stuff; vec3 glow; };
// stuff: 0 to 1 metal, 2 leaf, 3 lacquer over paint, 4 light, 5 water

float line(float x, float at_x, float half_wide) {
  float soft = max(fwidth(x), 1.0e-4);
  return 1.0 - smoothstep(half_wide - soft * 0.5, half_wide + soft, abs(x - at_x));
}
float box(vec2 p, vec2 middle, vec2 half_size, float round_by) {
  vec2 q = abs(p - middle) - half_size + round_by;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - round_by;
}
float filled(float d, float soft) { return 1.0 - smoothstep(-soft * 0.5, soft * 0.5, d); }
float inside(vec2 p, vec2 middle, vec2 half_size, float round_by) {
  float d = box(p, middle, half_size, round_by);
  return filled(d, max(fwidth(d), 1.0e-4));
}
vec3 bend(vec3 n, vec3 t, vec2 slant) {
  vec3 b = normalize(cross(n, t));
  t = cross(b, n);
  return normalize(n + t * slant.x + b * slant.y);
}
vec2 slant(vec4 texel) { return texel.xy * 2.0 - 1.0; }

#ifndef CUT_ONLY
vec3 meadow(vec3 w, float mown, out float rough, out vec2 tilt) {
  vec4 a = texture(soil, w.xz * 0.43);
  vec4 b = texture(soil, w.zx * 0.061 + 0.3);
  vec4 c = texture(clouds, w.xz * 0.0043);
  vec4 e = texture(clouds, w.xz * 0.031);
  tilt = slant(a) * 0.55 + slant(b) * 0.35;
  rough = 0.92;
  float dry = smoothstep(0.35, 0.75, c.r * 0.7 + e.g * 0.45);
  vec3 lush = mix(vec3(0.036, 0.060, 0.014), vec3(0.070, 0.095, 0.022), a.b);
  vec3 straw = mix(vec3(0.115, 0.090, 0.034), vec3(0.20, 0.155, 0.065), a.b);
  vec3 tint = mix(lush, straw, dry * mix(1.0, 0.45, mown));
  float bare = smoothstep(0.66, 0.82, e.b * 0.7 + b.a * 0.45) * (1.0 - 0.6 * mown);
  return mix(tint, vec3(0.085, 0.060, 0.038) * (0.6 + 0.8 * a.b), bare) * (0.75 + 0.5 * b.b);
}

void ground(inout Skin s, vec3 w, float far, float road_far) {
  vec3 n = s.n;
  vec2 tilt;
  vec3 grass = meadow(w, 0.0, s.rough, tilt);
  float near = 1.0 - smoothstep(60.0, 260.0, far);
  float steep = 1.0 - n.y;
  vec3 weight = pow(abs(n), vec3(4.0));
  weight /= weight.x + weight.y + weight.z;
  float big = far > 900.0 ? 0.0021 : 0.045;
  // The scale jumps, so the slopes are taken before it does.
  vec3 wx = dFdx(w) * big, wy = dFdy(w) * big;
  vec4 stone = textureGrad(soil, w.zy * big, wx.zy, wy.zy) * weight.x + textureGrad(soil, w.xz * big, wx.xz, wy.xz) * weight.y + textureGrad(soil, w.xy * big, wx.xy, wy.xy) * weight.z;
  vec4 stone_far = texture(clouds, w.xz * 0.0011 + w.y * 0.0007);
  vec3 rock = mix(vec3(0.115, 0.105, 0.098), vec3(0.23, 0.21, 0.19), stone.b) * (0.7 + 0.6 * stone_far.g);
  // Woods seen from afar are a dark fleece.
  float fleece = texture(soil, w.xz * 0.011).b;
  vec3 woods = mix(vec3(0.010, 0.020, 0.010), vec3(0.050, 0.055, 0.020), fleece * fleece) ;
  float out_far = length(w.xz);
  float tree_line = 780.0 + 380.0 * stone_far.r;
  float wooded = smoothstep(900.0, 1350.0, out_far) * (1.0 - smoothstep(tree_line - 120.0, tree_line + 60.0, w.y)) * smoothstep(0.42, 0.55, stone_far.b + stone_far.r * 0.4);
  vec3 heath = mix(grass, vec3(0.095, 0.085, 0.045) * (0.6 + 0.7 * stone.b), smoothstep(700.0, 1500.0, out_far));
  float craggy = smoothstep(0.20, 0.34, steep + (stone.a - 0.5) * 0.16 + smoothstep(900.0, 1500.0, w.y) * 0.10);
  s.tint = mix(heath, woods, wooded);
  s.tint = mix(s.tint, rock, craggy);
  float snowy = smoothstep(1020.0, 1420.0, w.y + (stone_far.b - 0.5) * 500.0 + (stone.a - 0.5) * 160.0) * (1.0 - smoothstep(0.30, 0.52, steep));
  s.tint = mix(s.tint, vec3(0.80, 0.84, 0.90), snowy);
  s.rough = mix(s.rough, 0.62, snowy);
  vec3 rugged = normalize(n + vec3(slant(stone).x, 0.0, slant(stone).y) * mix(0.35, 0.75, craggy) * (1.0 - snowy * 0.8) * (far > 900.0 ? 0.6 : 0.8));
  s.n = normalize(mix(rugged, bend(n, vec3(1.0, 0.0, 0.0), tilt), near * (1.0 - craggy)));
  s.open = mix(1.0, 0.55 + 0.45 * stone.a, craggy);
}

void tarmac(inout Skin s, vec3 w, float left, float along, float kerbed, float line_at, float far) {
  float side = abs(left);
  vec3 ahead = normalize(vec3(-s.n.z, 0.0, s.n.x) + 1.0e-5);
  vec4 fine = texture(grain, w.xz * 0.9);
  vec4 wide = texture(grain, w.zx * 0.21 + 0.37);
  vec4 soft = texture(clouds, w.xz * 0.017);
  vec4 long_marks = texture(clouds, vec2(left * 0.16, along * 0.0021));
  float edge = 6.2 + (soft.g - 0.5) * 0.10;
  float wet_noise = soft.r * 0.62 + texture(clouds, w.xz * 0.0061 + 0.41).b * 0.55;

  // Stones, tar and the black that tyres leave where everyone drives.
  float tone = mix(0.063, 0.142, fine.b) * (0.80 + 0.45 * wide.b);
  float aside = (left - line_at) / 1.7;
  float groove = exp(-aside * aside);
  float streaks = smoothstep(0.38, 0.72, long_marks.r);
  tone *= 1.0 - 0.42 * groove * (0.55 + 0.45 * streaks);
  tone *= 0.86 + 0.26 * soft.b;
  vec3 tint = vec3(1.0, 0.985, 0.96) * tone;
  float rough = mix(0.86, 0.70, fine.b) - 0.13 * groove;
  vec2 tilt = slant(fine) * 0.85 + slant(wide) * 0.3;

  // The seam where two lanes were laid side by side, and repairs across it.
  float seam = line(left + (soft.a - 0.5) * 0.12, 0.15, 0.012);
  // Shapes that repeat take their soft edge from the road itself, which has no seams.
  float even = max(max(fwidth(left), fwidth(along)), 1.0e-4);
  float bay = floor(along / 37.0);
  float patch_in = filled(box(vec2(left, mod(along, 37.0)), vec2(hash12(vec2(bay, 3.0)) * 7.0 - 3.5, 18.0), vec2(1.3, 2.0 + 9.0 * hash12(vec2(bay, 5.0))), 0.08), even) * step(0.62, hash12(vec2(bay, 9.0)));
  tint = mix(tint, tint * 0.62, patch_in);
  tint *= 1.0 - 0.6 * seam;
  float crack = (1.0 - smoothstep(0.0, 0.035, abs(texture(clouds, w.xz * 0.043).a - 0.5))) * smoothstep(0.55, 0.7, soft.g);
  tint *= 1.0 - 0.55 * crack;

  // Paint on the road, worn where it is driven on.
  float worn = smoothstep(0.12, 0.55, fine.a + soft.g * 0.5 - 0.25);
  float white = line(side, 5.86, 0.075);
  float start = inside(vec2(left, along), vec2(0.0, 150.0), vec2(5.7, 0.62), 0.0);
  float squares = step(0.5, fract((floor(left / 0.42) + floor((along - 150.0) / 0.42)) * 0.5));
  white = max(white, start * squares);
  float slot = floor((146.0 - along) / 8.0);
  float in_slot = mod(146.0 - along, 8.0);
  if (slot >= 0.0 && slot < 6.0) {
    float where = mod(slot, 2.0) < 0.5 ? 2.3 : -2.3;
    white = max(white, filled(box(vec2(left, in_slot), vec2(where, 0.6), vec2(1.15, 0.07), 0.0), even));
    white = max(white, filled(box(vec2(abs(left - where), in_slot), vec2(1.1, 1.0), vec2(0.06, 0.45), 0.0), even));
  }
  tint = mix(tint, vec3(0.62, 0.61, 0.58), white * mix(0.35, 0.95, worn));
  tint = mix(tint, tint * vec3(0.25), start * (1.0 - squares) * 0.6);
  rough = mix(rough, 0.55, white);

  // Water lies in the hollows. It fills the stones first, then covers them.
  float low = wet_noise + (1.0 - fine.a) * 0.13 + smoothstep(3.5, 6.0, side) * 0.07 - groove * 0.05;
  float damp = smoothstep(0.52, 0.70, low) * mood.x;
  // Keep the larger puddles in step with motion.squeeze at each contact.
  float hollow = sin(along * 0.19 + left * 0.75) + sin(along * 0.061 - left * 1.65);
  float pool = max(smoothstep(0.735, 0.775, low), smoothstep(0.86, 1.65, hollow)) * mood.x;
  tint *= mix(1.0, 0.52, damp);
  rough = mix(rough, 0.34, damp * 0.8);
  rough = mix(rough, 0.035, pool);
  tilt *= mix(0.78, 0.29, damp) * (1.0 - pool);
  // Capillary rings where rain hits standing water.
  vec2 cells = w.xz * 4.0;
  float age = fract(eye.w * 1.9 + hash12(floor(cells)));
  vec2 ripple = fract(cells) - 0.5;
  float radius = length(ripple);
  float wave = radius - age * 0.44;
  tilt += ripple * sin(wave * 93.0) * exp(-abs(wave)*25.0) * 0.34 * pool * (1.0-age);

  // Kerbs, and grass beyond.
  float on_kerb = smoothstep(edge - 0.02, edge + 0.02, side) * (1.0 - smoothstep(7.32, 7.36, side)) * step(0.35, kerbed);
  float red = step(0.5, fract(along / 2.4));
  vec3 kerb = mix(vec3(0.55, 0.54, 0.50), vec3(0.42, 0.028, 0.020), red) * (0.55 + 0.45 * worn) * (0.8 + 0.3 * soft.b);
  tint = mix(tint, kerb, on_kerb);
  rough = mix(rough, 0.5, on_kerb);
  tilt = mix(tilt, slant(wide) * 0.4, on_kerb);
  float grown = side > 6.2 ? (1.0 - on_kerb) * smoothstep(edge, edge + 0.25, side + (fine.a - 0.5) * 0.5) : 0.0;
  float turf_rough;
  vec2 turf_tilt;
  vec3 turf = meadow(w, 1.0 - smoothstep(10.0, 13.0, side), turf_rough, turf_tilt);
  // Gravel and rubber crumbs collect along the edge.
  turf = mix(vec3(0.12, 0.105, 0.085) * (0.5 + fine.b), turf, smoothstep(0.0, 0.7, side - 7.3 + (soft.r - 0.5) * 0.9 + (fine.a - 0.5) * 0.4));
  s.tint = mix(tint, turf, grown);
  s.rough = mix(rough, turf_rough, grown);
  tilt = mix(tilt, turf_tilt, grown);
  float calm = 1.0 - smoothstep(25.0, 140.0, far) * 0.75;
  s.n = bend(s.n, vec3(1.0, 0.0, 0.0), tilt * calm);
  // Far away the stones are too small to see, but they still scatter the light.
  s.open = mix(0.72 + 0.28 * fine.a, 1.0, max(pool, 1.0 - calm));
}

float digit_ink(vec2 p, float n) {
  // Digits sit in the first row of the letters, one cell each.
  float cell = 16.0 + n;
  vec2 cell_at = vec2(mod(cell, 16.0), floor(cell / 16.0));
  float d = texture(letters, (cell_at + clamp(vec2(p.x, 1.0 - p.y), 0.0, 1.0)) / vec2(16.0, 6.0)).r;
  float soft = max(fwidth(d), 0.01);
  vec2 out_by = abs(p - 0.5);
  return max(out_by.x, out_by.y) > 0.5 ? 0.0 : smoothstep(0.5 - soft, 0.5 + soft, d);
}

// Racing vinyl wraps over the shoulders and across the tailgate.
vec3 livery(vec3 q) {
  float x = abs(q.x);
  float run = q.z + 0.6 * x;
  float y = q.y + 0.08 * sin(run * 3.0);
  vec3 dark = vec3(0.006, 0.009, 0.023);
  vec3 c = coat.rgb;
  if (badge.w == 8.0) {
    // Tentacles, with a row of suckers down each one.
    float v = x + sin(q.z * 4.0 + q.y * 5.0) * 0.07;
    float arm = min(abs(v - 0.42), abs(v - 0.66));
    float spots = length(vec2(arm, mod((q.y + q.z) * 0.94, 0.114) - 0.057));
    c = mix(c, dark, line(arm, 0.0, 0.10));
    c = mix(c, badge.rgb, line(arm, 0.0, 0.072));
    c = mix(c, coat.rgb, line(spots, 0.0, 0.027));
  } else if (badge.w == 22.0) {
    c = mix(c, dark, line(y, 0.69, 0.13));
    c = mix(c, badge.rgb, smoothstep(0.55, 0.57, x - q.z * 0.21 - abs(y - 0.66)));
  } else if (badge.w == 42.0) {
    float koi = sin(run * 5.0 + q.x * 5.0) + cos(y * 10.0 - run) + sin(y * 14.0 + x * 7.0);
    c = mix(c, badge.rgb, smoothstep(0.0, 0.09, koi));
    c = mix(c, dark, smoothstep(1.7, 1.8, koi));
  } else if (badge.w == 11.0) {
    float bars = sin(run * 16.0 + 5.0 * y + x * 10.0);
    c = mix(c, badge.rgb, smoothstep(0.08, 0.2, bars));
    c *= 1.0 - 0.6 * line(bars, 0.52, 0.12);
  } else if (badge.w == 99.0) {
    c = mix(c, badge.rgb, line(y, 0.60, 0.11));
    vec2 grid = vec2(q.z + q.x, y) * 6.0;
    float spot = length(fract(grid) - 0.5);
    c = mix(c, dark, line(spot, 0.0, 0.13 + hash12(floor(grid)) * 0.12));
  } else {
    float bands = sin(run * 5.0 + x * 3.0 + y);
    c = mix(c, dark, smoothstep(0.13, 0.19, bands));
    c = mix(c, badge.rgb, smoothstep(0.37, 0.45, bands));
  }
  return c;
}

void bodywork(inout Skin s, vec3 q, vec3 m, bool whole) {
  s.stuff = 3.0;
  s.rough = 0.30;
  vec3 paint = coat.rgb;
  float side = abs(q.x);
  if (!whole) {
    s.tint = paint;
    return;
  }
  paint = livery(q);

  // Gaps between the panels.
  float gap = 0.0;
  bool flank = side > 0.55 && abs(m.x) > 0.35;
  if (flank) {
    float front = 0.86 - 0.10 * (1.0 - smoothstep(0.2, 0.75, q.y));
    float rear = -0.52 - 0.18 * smoothstep(0.3, 0.8, q.y);
    float high = step(0.19, q.y);
    gap = max(gap, line(q.z, front, 0.0028) * high);
    gap = max(gap, line(q.z, rear, 0.0028) * high);
    gap = max(gap, line(q.y, 0.19, 0.003) * step(rear, q.z) * step(q.z, front));
  }
  if (m.y > 0.3) {
    gap = max(gap, line(side - 0.70 + 0.10 * smoothstep(1.3, 2.1, q.z), 0.0, 0.0028) * step(1.0, q.z) * step(q.z, 2.02));
    gap = max(gap, line(q.z, 2.02 - 0.18 * q.x * q.x, 0.0028) * step(side, 0.61));
    gap = max(gap, line(side, 0.70, 0.0028) * step(-2.0, q.z) * step(q.z, -0.9));
    gap = max(gap, line(q.z, -2.0, 0.0028) * step(side, 0.70));
  }

  float black = 0.0; // unpainted parts
  float hole = 0.0;  // where it is too dark to see in
  vec3 glow_here = vec3(0.0);
  if (flank) {
    for (int i = 0; i < 3; i++) {
      float gill = line(q.z + 0.28 * q.y, 0.65 + float(i) * 0.092, 0.019) * line(q.y, 0.57, 0.116);
      hole = max(hole, gill);
    }
    // The number on the door.
    vec2 plate = vec2((q.z - 0.10) * -sign(q.x), q.y - 0.50);
    float disc = inside(plate, vec2(0.0), vec2(0.20, 0.165), 0.02);
    vec3 card = vec3(0.86, 0.86, 0.83);
    float tens = floor(badge.w / 10.0);
    float ink = digit_ink((plate + vec2(0.15, 0.12)) / vec2(0.15, 0.24), tens) + digit_ink((plate + vec2(0.0, 0.12)) / vec2(0.15, 0.24), badge.w - tens * 10.0);
    paint = mix(paint, mix(card, vec3(0.012), min(ink, 1.0)), disc);
  }
  if (q.z > 1.4) {
    // The mouth: one wide opening, with a mesh deep inside.
    float mouth = inside(vec2(q.x, q.y), vec2(0.0, 0.395), vec2(0.50 , 0.075), 0.05);
    float cheeks = inside(vec2(side, q.y), vec2(0.70, 0.27), vec2(0.105, 0.085), 0.04) * step(1.55, q.z);
    hole = max(hole, max(mouth, cheeks));
    black = max(black, max(inside(vec2(q.x, q.y), vec2(0.0, 0.395), vec2(0.525, 0.10), 0.07), 1.0 - smoothstep(0.15, 0.155, q.y)));
    // Lamps under a clear lid, slanting back over the wings.
    vec2 l = vec2(side - 0.62, q.y - 0.655 - (side - 0.62) * 0.30);
    float lid = inside(l, vec2(0.0), vec2(0.155, 0.036), 0.025) * step(0.0, m.z + 0.35);
    float bar = inside(l, vec2(0.0, 0.021), vec2(0.135, 0.0045), 0.003);
    vec2 cell = vec2(mod(l.x + 0.10, 0.066) - 0.033, l.y + 0.008);
    float bulb = (1.0 - smoothstep(0.010, 0.013, length(cell))) * step(abs(l.x), 0.10);
    black = max(black, lid);
    s.rough = mix(s.rough, 0.03, lid);
    paint = mix(paint, vec3(0.01), lid);
    glow_here += lid * (bar * vec3(9.0, 10.0, 11.5) + bulb * vec3(16.0, 16.5, 17.0));
    // Two nostrils in the bonnet.
    float nostril = inside(vec2(side, q.z), vec2(0.36, 1.56), vec2(0.13, 0.10 - 0.05 * side), 0.03) * step(0.3, m.y);
    hole = max(hole, nostril * step(0.3, fract(q.z * 28.0)));
    black = max(black, nostril);
  }
  if (q.z < -1.9) {
    float panel = inside(vec2(side, q.y), vec2(0.70, 0.72), vec2(0.148, 0.164), 0.055) * step(m.z, -0.2);
    black = max(black, panel);
    vec2 lamp = vec2(side - 0.70, q.y - 0.72);
    float led = line(length(lamp), 0.098, 0.013);
    float lens = line(length(lamp), 0.0, 0.122);
    float facets = 0.60 + 0.40 * sin(atan(lamp.x,lamp.y) * 18.0);
    glow_here += panel * lens * facets * vec3(0.48,0.015,0.009);
    float core = line(length(lamp), 0.0, 0.066);
    glow_here += panel * vec3(8.0, 0.12, 0.025) * (led * (0.8 + coat.w) + core * coat.w);
    black = max(black, 1.0 - smoothstep(0.385, 0.395, q.y));
    black = max(black, inside(vec2(q.x,q.y), vec2(0.0,0.60), vec2(0.25,0.078),0.018));
    // A plate for the number.
    float plate = inside(vec2(q.x, q.y), vec2(0.0, 0.60), vec2(0.17, 0.042), 0.006) * step(m.z, -0.2);
    hole *= 1.0 - plate;
    if (plate > 0.0) {
      vec2 p = (vec2(-q.x, q.y - 0.60) + vec2(0.055, 0.032)) / vec2(0.055, 0.064);
      float tens = floor(badge.w / 10.0);
      float ink = digit_ink(p, tens) + digit_ink(p - vec2(1.0, 0.0), badge.w - tens * 10.0);
      black *= 1.0 - plate;
      paint = mix(paint, mix(vec3(0.72), vec3(0.01), ink), plate);
    }
  }
  s.tint = mix(paint, vec3(0.012), black);
  s.rough = mix(s.rough, min(s.rough, 0.30), black);
  if (black > 0.5) s.stuff = 0.0;
  // The mesh shows a little; the rest of a hole does not.
  float net = step(0.72, max(abs(fract((q.x + q.y + q.z) * 45.0) - 0.5), abs(fract((q.x - q.y + q.z) * 45.0) - 0.5)) * 2.0);
  s.tint = mix(s.tint, vec3(0.002) + net * 0.02, hole);
  s.rough = mix(s.rough, 0.6, hole);
  s.open *= mix(1.0, 0.25, hole);
  s.tint *= 1.0 - 0.93 * gap;
  s.open *= 1.0 - 0.7 * gap;
  s.rough = mix(s.rough, 0.7, gap);
  // Road grit thrown back along each sill. Use two scales to break up
  // the edge of the drying spray and keep individual specks close up.
  vec2 panelUV = vec2(q.z + q.x, q.y);
  float dust = texture(grain, panelUV * 0.78).a;
  float plume = texture(clouds, panelUV * vec2(0.32, 0.61)).b;
  float dirt = (1.0 - smoothstep(0.15, 0.74, q.y - 0.21 * (plume - 0.5))) * (0.36 + dust * 1.36);
  s.rough *= 0.77 + 0.18 * plume;
  s.tint = mix(s.tint, vec3(0.055, 0.048, 0.040), dirt * 0.55);
  s.rough = mix(s.rough, 0.6, dirt * 0.6);
  // Drops bead on the clear coat. Fade before the beads become subpixel.
  if (s.stuff == 3.0 && length(at) < 8.0) {
    vec2 cell = (q.xz + q.y * vec2(0.43, 0.79)) * 76.0;
    vec2 bead = fract(cell) - 0.5;
    float wet = (1.0 - smoothstep(0.08,0.23,length(bead))) * step(0.72,hash12(floor(cell)));
    s.n = normalize(s.n + vec3(bead.x,0.0,bead.y) * wet * (1.0 - smoothstep(2.0,8.0,length(at))));
    s.rough -= 0.08 * wet;
  }
  s.glow = glow_here;
  if (dot(glow_here, vec3(1.0)) > 0.05) s.stuff = 4.0;
}
#endif

void main() {
  vec3 w = at + eye.xyz;
  Skin s;
  s.tint = colour.rgb;
  s.open = 1.0;
  s.n = normalize(facing);
  s.rough = float(made.x) / 255.0;
  s.stuff = float(made.y) / 255.0;
  s.glow = vec3(0.0);
  uint kind = made.z;
  float extra = float(made.w) / 255.0;

#ifdef LEAF
  vec4 leaf = texture(twig, skin);
  if (kind == 1u) {
    float lod = max(0.0, log2(length(fwidth(skin)) * 256.0));
    if (leaf.a * (1.0 + lod * 0.28) < 0.42) discard;
    vec3 autumn = mix(vec3(0.021, 0.038, 0.014), vec3(0.052, 0.058, 0.016), colour.a);
    if (fract(colour.a * 7.3) > 0.80) autumn = mix(vec3(0.20, 0.105, 0.016), vec3(0.26, 0.16, 0.028), colour.a);
    s.tint = autumn * (0.45 + 1.1 * leaf.g) * (0.55 + 0.6 * colour.g);
    s.rough = 0.72;
    s.stuff = 2.0;
    s.open = colour.r;
  } else {
    s.tint = vec3(0.060, 0.045, 0.034) * (0.5 + texture(soil, vec2(skin.x * 4.0, local.y * 9.0)).b);
  }
#elif defined(FAR)
  vec2 flip = vec2(colour.a > 0.5 ? 1.0 - skin.x : skin.x, skin.y);
  vec4 seen = texture(tree_tint, flip);
  float lod = max(0.0, log2(length(fwidth(skin)) * 256.0));
  if (seen.a * (1.0 + lod * 0.35) < 0.45) discard;
  vec4 way = texture(tree_face, flip);
  vec3 bent = way.xyz * 2.0 - 1.0;
  if (colour.a > 0.5) bent.x = -bent.x;
  vec3 forth = s.n;
  vec3 right = vec3(forth.z, 0.0, -forth.x);
  s.n = normalize(right * bent.x + vec3(0.0, bent.y, 0.0) + forth * bent.z);
  vec3 autumn = mix(vec3(0.021, 0.038, 0.014), vec3(0.052, 0.058, 0.016), colour.a);
  if (fract(colour.a * 7.3) > 0.80) autumn = mix(vec3(0.20, 0.105, 0.016), vec3(0.26, 0.16, 0.028), colour.a);
  s.tint = autumn * (0.3 + 1.6 * seen.g / max(seen.a, 0.2));
  s.open = way.a;
  s.rough = 0.75;
  s.stuff = 2.0;
#elif defined(GRASS)
  float dry = smoothstep(0.35, 0.75, texture(clouds, w.xz * 0.0043).r * 0.7 + texture(clouds, w.xz * 0.031).g * 0.45);
  vec3 lush = mix(vec3(0.034, 0.058, 0.013), vec3(0.085, 0.115, 0.026), skin.y);
  vec3 straw = mix(vec3(0.11, 0.085, 0.032), vec3(0.30, 0.225, 0.095), skin.y);
  s.tint = mix(lush, straw, clamp(dry + (colour.a - 0.5) * 0.7, 0.0, 1.0));
  s.open = 0.35 + 0.65 * skin.y;
  s.rough = 0.68;
  s.stuff = 2.0;
#else
  #ifndef OUTSIDE
  // The driver sees only the bonnet. Keep the whole shell in shadow passes.
  if (coat.w > 1.5 && local.z < 1.14) discard;
  #endif
  if (kind == 3u && extra > 0.5) {
    // Room for the wheels.
    float hub = min(length(vec2(local.z - 1.32, local.y - 0.345)), length(vec2(local.z + 1.32, local.y - 0.345)));
    if (hub < 0.436 && abs(local.x) > 0.52) discard;
    if (local.y < 0.36 && hub < 0.46 && abs(local.x) > 0.52) discard;
  }
  #ifndef CUT_ONLY
  float far = length(at);
  if (kind == 1u) ground(s, w, far, skin.x);
  else if (kind == 2u) tarmac(s, w, skin.x, skin.y, extra, sqrt(colour.r) * 12.0 - 6.0, far);
  else if (kind == 3u) bodywork(s, local, normalize(face_local), extra > 0.5);
  else if (kind == 4u) {
    vec3 n = normalize(face_local);
    // Slightly crowned glass with a rubber seal along the window frame.
    if (dot(n, local) < 0.0) s.n = -s.n;
    s.n = normalize(s.n + vec3(0.0, (local.y - 1.16) * 0.32, 0.0));
    float post = line(local.z, -0.82, 0.036) * step(0.5, abs(n.x));
    float sill = 1.0 - smoothstep(0.968, 0.98, local.y);
    s.tint = mix(vec3(0.003, 0.007, 0.012), coat.rgb, sill);
    float heater = line(mod(local.y, 0.046), 0.023, 0.0007);
    if (n.z < -0.5) s.tint += vec3(0.054,0.035,0.017) * heater;
    s.rough = mix(0.059, 0.28, max(post, sill));
    if (sill > 0.5) s.stuff = 3.0;
    if (n.z < -0.5) {
      // Rear glass carries the team emblem.
      vec2 p = vec2(local.x, local.y - 1.24);
      float logo;
      if (badge.w == 8.0) {
        float head = max(abs(p.x) + 0.73 * p.y - 0.147, -p.y - 0.018);
        float arms = abs(mod(p.x + sin(p.y * 46.0) * 0.012, 0.071) - 0.035);
        logo = max(filled(head, 0.009), line(arms, 0.0, 0.021) * line(p.x, 0.0, 0.14) * line(p.y, -0.086, 0.088));
        logo *= 1.0 - line(length(vec2(abs(p.x) - 0.058, p.y - 0.034)), 0.0, 0.025);
      } else {
        float fish = length(p * vec2(0.52, 1.0)) - 0.115;
        float fin = max(abs(p.y) - (p.x - 0.14) * 0.8, p.x - 0.34);
        logo = filled(min(fish, fin), 0.012) * (1.0 - line(length(p + vec2(0.125,-0.024)), 0.0, 0.022));
      }
      s.tint = mix(s.tint, badge.rgb, logo);
      s.rough += 0.36 * logo;
    }
  }
  else if (kind == 5u) { s.glow = colour.rgb * extra * 40.0; s.stuff = 4.0; }
  else if (kind == 6u) { s.tint = texture(signs, skin).rgb; s.tint *= s.tint; }
  else if (kind == 7u) {
    vec2 a = texture(clouds, w.xz * 0.06 + eye.w * vec2(0.010, 0.006)).rg - texture(clouds, w.xz * 0.06 + eye.w * vec2(0.010, 0.006) + 0.013).rg;
    vec2 b = texture(clouds, w.zx * 0.017 - eye.w * vec2(0.004, 0.003)).ba - texture(clouds, w.zx * 0.017 - eye.w * vec2(0.004, 0.003) + 0.013).ba;
    float calm = 1.0 / (1.0 + far * 0.012);
    s.n = normalize(vec3((a.x + b.x) * 0.55 * calm, 1.0, (a.y + b.y) * 0.55 * calm));
    // Opposing capillary waves break up the reflection of the far bank.
    vec2 wave = vec2(sin(dot(w.xz,vec2(0.8,2.1)) + eye.w * 1.4),
                     cos(dot(w.xz,vec2(-1.6,0.5)) - eye.w));
    s.n = normalize(s.n + vec3(wave.x,0.0,wave.y) * 0.034);
    float bed = texture(chart, (w.xz + 1536.0) / 3072.0).r;
    float shallow = 1.0 - smoothstep(0.0, 3.8, w.y - bed);
    s.tint = mix(vec3(0.009,0.047,0.058), vec3(0.045,0.155,0.142), shallow);
    s.rough = 0.08 + 0.09 * shallow;
    s.stuff = 5.0;
  }
  else if (kind == 8u) {
    // Tread on top, ribs on the wall.
    float r = length(local.yz);
    float tread = smoothstep(0.339, 0.342, r);
    float cut = max(line(abs(local.x), 0.035, 0.006), line(abs(local.x), 0.085, 0.005));
    s.open = 1.0 - 0.7 * cut * tread;
    s.tint = mix(vec3(0.020), vec3(0.028), tread) * (1.0 - 0.6 * cut * tread);
    float ring = line(r, 0.262, 0.0025) + line(r, 0.318, 0.002);
    s.tint += 0.02 * ring;
    float mark = inside(vec2(atan(local.y, local.z) * 0.29, r), vec2(0.0, 0.290), vec2(0.13, 0.009), 0.002)
      + inside(vec2(atan(-local.y, -local.z) * 0.29, r), vec2(0.0, 0.290), vec2(0.13, 0.009), 0.002);
    s.tint = mix(s.tint, vec3(0.55, 0.40, 0.03), mark * 0.8 * (1.0 - tread));
  }
  else if (kind == 9u) {
    // Carbon: threads that go over two and under two.
    vec2 c = (abs(face_local.y) > 0.6 ? local.xz : abs(face_local.x) > 0.6 ? local.zy : local.xy) * 160.0;
    float over = step(2.0, mod(floor(c.x) + floor(c.y), 4.0));
    float fade_out = clamp(1.0 - fwidth(c.x), 0.0, 1.0);
    s.tint = vec3(mix(0.016, mix(0.010, 0.030, over), fade_out));
    s.rough = 0.24;
    s.stuff = 3.0;
  }
  else if (kind == 10u) {
    if (start_lights < 0.0 || start_lights > 4.0 * extra + 0.5) {
      s.stuff = 4.0;
      s.glow = mix(vec3(0.25, 16.0, 1.4), vec3(24.0, 0.15, 0.055), step(0.0, start_lights));
    }
  }
  else if (extra > 0.0) s.open = extra;
  #endif
#endif

#ifdef SHADOW
  return;
#elif defined(CAPTURE)
  out_tint = vec4(0.0, 0.25 + 0.5 * texture(twig, skin).g, 0.0, 1.0);
  out_face = vec4(s.n * 0.5 + 0.5, s.open);
  out_drift = vec2(0.0);
#else
  #ifdef MIRROR
  // What the paint reflects needs less care.
  vec2 key = (w.xz + 1536.0) / 3072.0;
  vec2 ground_at = texture(chart, key).rg;
  float lit = smoothstep(-5.0, 0.4, w.y - ground_at.g);
  float d = max(dot(s.n, sun.xyz), 0.0);
  if (s.stuff > 1.5 && s.stuff < 2.5) d = d * 0.6 + 0.25;
  vec3 c = s.tint * (SUN * d * lit * mix(0.6, 1.0, s.open) + from_above(s.n) * s.open) + s.glow;
  float far_off = length(at);
  float through = haze(normalize(at), far_off);
  c = mix(textureLod(heaven, normalize(at * vec3(1.0, 0.0, 1.0) + vec3(0.0, 0.05, 0.0) * far_off), 4.0).rgb * 0.8, c, through);
  light = vec4(min(c, vec3(60.0)), 1.0);
  #else
  // Glittering normals make noise, so what the eye cannot resolve becomes roughness.
  vec3 dx = dFdx(s.n), dy = dFdy(s.n);
  float busy = min(0.18, 0.35 * (dot(dx, dx) + dot(dy, dy)));
  s.rough = sqrt(clamp(s.rough * s.rough + (s.stuff > 1.5 && s.stuff < 2.5 ? 0.0 : busy * 0.5), 0.0, 1.0));
  vec3 kept = s.stuff > 3.5 && s.stuff < 4.5 ? s.glow / (1.0 + max(s.glow.r, max(s.glow.g, s.glow.b))) : s.tint;
  if (s.stuff > 3.5 && s.stuff < 4.5) s.rough = max(s.glow.r, max(s.glow.g, s.glow.b));
  out_tint = vec4(sqrt(clamp(kept, 0.0, 1.0)), s.open);
  out_face = vec4(fold(s.n), s.rough, s.stuff);
  out_drift = (now.xy / now.w - before.xy / before.w) * 0.5;
  #endif
#endif
}
