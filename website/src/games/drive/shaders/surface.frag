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
// Interleaved colour / tangent normal + ambient occlusion, then cutouts.
uniform sampler2DArray materials;
vec3 material(vec2 uv, float layer) {
  return texture(materials, vec3(uv, layer)).rgb;
}
vec3 albedo(vec2 uv, float layer) {
  vec3 c = material(uv, layer);
  return c * c;
}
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
void ground(inout Skin s, vec3 w, float far) {
  vec2 uv = w.xz / 2.35;
  vec3 relief = material(uv, 3.0);
  vec3 loam = albedo(uv, 2.0);
  vec4 patches = texture(clouds, w.xz * 0.024);
  float steep = smoothstep(0.1, 0.4, 1.0 - s.n.y + 0.18 * patches.z);
  vec2 slope = w.xz / 3.0 + vec2(0.0, w.y * 0.35);
  vec3 moss = albedo(slope, 6.0);
  s.tint = mix(loam * vec3(0.82, 1.08, 0.83), moss * 0.29, steep);
  s.n = normalize(s.n + vec3(relief.r - 0.5, 0.0, relief.g - 0.5) * 0.95);
  s.open = mix(0.54, 0.88, patches.x) * relief.b;
  s.rough = mix(0.85, 0.56, patches.g);
  s.tint *= mix(1.0, 0.52, smoothstep(20.0, 115.0, far));
}

// A crown, two wheel paths and the ragged, stony shoulders of a logging
// road. Project the larger texture in world space so the repeats never
// line up with the finer texture, which follows the bends.
void gravel(inout Skin s, vec3 w, float left, float lap, float line_at, float far) {
  vec4 cloud = texture(clouds, w.xz * 0.033);
  vec4 broken = texture(clouds, vec2(left * 0.53, lap * 289.0));
  float side = abs(left);
  float margin = side + 0.69 * (cloud.b - 0.5) + 0.51 * (broken.b - 0.5);
  float verge = smoothstep(3.14, 4.12, margin);
  float rut = 1.0 - smoothstep(0.06, 0.40, abs(side - 0.72));
  float path = abs(left - line_at * 0.69 + (broken.g - 0.5) * 0.15);
  float tracks = 1.0 - smoothstep(0.04, 0.42, abs(path - 0.73));
  float worn = clamp(0.82 * tracks + 0.35 * rut, 0.0, 1.0);
  vec2 fine = vec2(left / 3.15, -lap * 1294.0);
  vec2 wide = w.xz * 0.173;
  vec3 stones = albedo(fine, 0.0);
  vec3 relief = material(fine, 1.0);
  vec3 pebble = material(wide, 1.0);
  vec3 soil = albedo(w.xz / 2.35, 2.0);
  vec3 loam = material(w.xz / 2.35, 3.0);
  vec3 mud = mix(vec3(0.056, 0.040, 0.024), soil, 0.40);
  float grit = clamp(0.41 + 0.47 * broken.a + 0.32 * cloud.g - 0.63 * worn, 0.0, 1.0);
  vec3 road = mix(mud, stones * vec3(0.77,0.70,0.61), grit);
  road *= (0.66 + 0.56 * cloud.r) * (0.55 + 0.54 * pebble.b);
  road *= 1.0 - 0.21 * worn;
  vec2 tilt = (relief.rg - 0.5) * (0.48 + 0.57 * grit) + (pebble.rg - 0.5) * 0.43;

  // Match circuit.water at tyre scale. Small stones stand proud of the film.
  float phase = lap * 2.0 * PI;
  float hollow = sin(phase * 123.0 + left * 0.75) + sin(phase * 40.0 - left * 1.65) + rut * 0.45;
  float water = hollow + (broken.g - 0.5) * 0.73 + (0.8 - relief.b) * 0.61;
  float pool = smoothstep(1.08, 1.40, water) * mood.x;
  float damp = smoothstep(-0.49, 1.04, water + 0.72 * worn) * mood.x;
  road *= 1.0 - damp * 0.42;
  float rough = mix(0.71 - 0.13 * worn, 0.31, damp);
  rough = mix(rough, 0.051, pool);
  tilt *= (1.0 - pool) * (1.0 - 0.48 * damp);
  vec2 cell = w.xz * 3.1;
  float age = fract(eye.w * 1.6 + hash12(floor(cell)));
  vec2 ripple = fract(cell) - 0.5;
  float wave = length(ripple) - age * 0.42;
  tilt += ripple * sin(wave * 117.0) * exp(-abs(wave)*25.0) * 0.20 * pool * (1.0-age);

  // The water in the ruts reflects as a dielectric over dark soil.
  s.tint = mix(road, soil * vec3(0.89, 1.20, 0.81), verge);
  s.rough = mix(rough, 0.74, verge);
  tilt = mix(tilt, loam.xy - 0.5, verge);
  float calm = 1.0 - smoothstep(20.0, 115.0, far) * 0.76;
  s.n = bend(s.n, vec3(1.0, 0.0, 0.0), tilt * calm);
  s.open = mix(mix(0.54 + 0.46 * relief.b, 1.0, pool), loam.b * 0.68, verge);
  if (pool > 0.45 && verge < 0.5) s.stuff = 5.0;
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

float race_number(vec2 p) {
  float tens = floor(badge.w / 10.0);
  return min(1.0, digit_ink(p, tens) + digit_ink(p - vec2(1.0, 0.0), badge.w - tens * 10.0));
}

// Enamel, mouldings, panel joints and a simple period door number.
void bodywork(inout Skin s, vec3 q, vec3 m, bool panel) {
  bool panda = badge.w == 86.0;
  bool trabi = badge.w == 6.0;
  bool escort = badge.w == 18.0;
  float flank = abs(m.x);
  float side = abs(q.x);
  float along = q.z * sign(q.x);
  s.stuff = 3.0;
  s.rough = 0.265;
  s.tint = coat.rgb;
  if (panel) {
    float gap = 0.0;
    float strip = 0.0;
    if (panda) {
      // Black lower half with two narrow stripes just below the crease.
      float belt = 0.496 - 0.017 * q.z;
      strip = max(1.0 - smoothstep(belt, belt + 0.006, q.y), line(q.y, belt + 0.022, 0.007));
      strip = max(strip, step(q.z, -1.99) * (1.0 - smoothstep(0.827, 0.836, q.y)));
    }
    if (flank > 0.30) {
      float front = 0.79 - 0.072 * smoothstep(0.2,0.65,q.y);
      float rear = -0.57 - 0.03 * smoothstep(0.42,0.71,q.y);
      gap = max(line(q.z, front, 0.003),line(q.z, rear, 0.0035));
      gap = max(gap,line(q.y, 0.224, 0.003));
      if (!panda) {
        strip = line(q.y - 0.014*q.z, trabi ? 0.651 : 0.456, trabi ? 0.007 : 0.026);
        if (escort) strip = max(strip, line(q.y, 0.36, 0.051));
      }
    }
    if (m.y > 0.40) {
      gap = max(gap, line(side + 0.049 * smoothstep(1.0, 2.0, q.z),0.657,0.003) * step(0.84,q.z));
      gap = max(gap, line(q.z,1.98 - 0.11*q.x*q.x,0.004) * step(side,0.61));
      if (escort) strip = max(strip, line(side, 0.18, 0.11));
    }
    s.tint = mix(s.tint, panda || escort || trabi ? badge.rgb : vec3(0.012),strip);
    if (flank > 0.36) {
      vec2 plate = vec2(-along, q.y - 0.53);
      float disc = inside(plate, vec2(0.0,0.0), vec2(0.202,0.164), 0.012);
      float ink = race_number((plate + vec2(0.167,0.135)) / vec2(0.167,0.27));
      s.tint = mix(s.tint, mix(vec3(0.82,0.81,0.74),vec3(0.011),ink),disc);
    }
    s.tint *= 1.0 - 0.91 * gap;
    s.open *= 1.0 - 0.7 * gap;
    s.rough = mix(s.rough, 0.7, gap);
    // Mud kicked up at the wheels dries in a fan behind each opening.
    vec2 uv = vec2(q.z + q.x, q.y + 0.24 * q.z);
    float dust = texture(grain, uv * 0.88).a;
    float plume = texture(clouds, uv * vec2(0.47, 0.76)).b;
    float dirt = (1.0 - smoothstep(0.13,0.65,q.y - 0.19 * plume)) * (0.32 + dust * 1.18);
    float speck = smoothstep(0.32,0.69,dirt);
    s.tint = mix(s.tint, vec3(0.061,0.040,0.022), speck * (0.36 + 0.49 * plume));
    s.rough = mix(s.rough,0.63,speck * 0.8);
  }
  if (length(at) < 9.0) {
    vec2 drop = (q.xz + q.y * vec2(0.43, 0.79)) * 92.0;
    vec2 bead = fract(drop) - 0.5;
    float wet = (1.0 - smoothstep(0.06,0.24,length(bead))) * step(0.62,hash12(floor(drop)));
    s.n = normalize(s.n + vec3(bead.x,0.0,bead.y) * wet * (1.0 - smoothstep(2.0,8.0,length(at))));
    s.rough -= 0.075 * wet;
  }
}

// Lettering on the rear hatch. Reuse the game's distance field font.
float wordmark(vec2 st, int which) {
  const int text[21] = int[](84,82,85,69,78,79, 84,79,89,79,84,65, 84,87,73,78,32,67,65,77,32);
  int start = which * 6;
  float cells = which == 2 ? 8.0 : 6.0;
  vec2 p = vec2(st.x * cells, 1.0 - st.y);
  float cell = float(text[start + int(clamp(floor(p.x),0.0,cells-1.0))] - 32);
  vec2 atlas = vec2(mod(cell,16.0), floor(cell/16.0));
  float d = textureLod(letters, (atlas + vec2(fract(p.x),p.y)) / vec2(16.0,6.0), 0.0).r;
  return smoothstep(0.38,0.59,d);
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
  if (kind == 1u) {
    vec4 leaf = texture(materials, vec3(skin, 8.0));
    float lod = max(0.0, log2(length(fwidth(skin)) * 1024.0));
    if (leaf.a < mix(0.44, 0.125, smoothstep(0.0, 4.5, lod))) discard;
    vec3 tint = mix(vec3(0.69,0.90,0.79),vec3(0.98,1.04,0.71),colour.a);
    s.tint = leaf.rgb * leaf.rgb * tint * vec3(0.58,0.68,0.85);
    s.rough = 0.81;
    s.stuff = 2.0;
    s.open = colour.r;
  } else {
    vec2 bark = vec2(skin.x, w.y * 0.49);
    vec3 relief = material(bark, 5.0);
    s.tint = albedo(bark, 4.0) * vec3(0.64, 0.77, 0.68);
    s.n = bend(s.n, vec3(s.n.z, 0.001, -s.n.x), relief.xy - 0.5);
    s.open = relief.b * (0.50 + 0.35 * smoothstep(0.0, 0.15, local.y));
    s.rough = 0.59;
  }
#elif defined(FAR)
  vec2 flip = vec2(colour.a > 0.5 ? 1.0 - skin.x : skin.x, skin.y);
  vec4 seen = texture(tree_tint, flip);
  float lod = max(0.0, log2(length(fwidth(skin)) * 256.0));
  if (seen.a * (1.0 + lod * 0.19) < 0.43) discard;
  #ifndef CUT_ONLY
  vec4 way = texture(tree_face, flip) / max(seen.a, 0.2);
  vec3 bent = way.xyz * 2.0 - 1.0;
  if (colour.a > 0.5) bent.x = -bent.x;
  vec3 forth = s.n;
  vec3 right = vec3(forth.z, 0.0, -forth.x);
  s.n = normalize(right * bent.x + vec3(0.0, bent.y, 0.0) + forth * bent.z);
  vec3 leaf = seen.rgb / max(seen.a, 0.2);
  s.tint = leaf * leaf * mix(vec3(1.0), vec3(1.28,1.12,1.04), colour.a);
  // Resolve the photographed material independently of height. A branch
  // can hang below another tree's lowest needles, especially on the slope.
  s.open = way.a >= 0.5 ? (way.a-0.5)*2.0 : way.a*2.0;
  s.rough = 0.81;
  s.stuff = way.a >= 0.5 ? 2.0 : 0.0;
  #endif
#elif defined(GRASS)
  float seed = colour.a;
  if (kind == 14u) {
    #ifndef CUT_ONLY
    // Wet scree is chipped along a plane. Moss grows on the upper side.
    vec3 plane = normalize(cross(dFdx(at), dFdy(at)));
    if (dot(plane, s.n) < 0.0) plane = -plane;
    s.n = normalize(mix(s.n, plane, 0.49));
    vec2 uv = (w.xz + w.y * vec2(0.78, -0.51)) * 0.68;
    vec3 relief = material(uv, 7.0);
    vec3 rock = albedo(uv, 6.0);
    float layers = smoothstep(0.05, 0.83, s.n.y + seed - 0.47);
    float grey = dot(rock, vec3(0.34,0.44,0.22));
    s.tint = mix(grey * vec3(0.67,0.59,0.51), rock * vec3(0.71,0.81,0.65), layers);
    s.tint *= 0.35 + 0.63 * seed;
    s.n = bend(s.n, vec3(1.0, 0.014, 0.1), (relief.xy - 0.5) * 0.89);
    s.open = (0.32 + 0.59 * smoothstep(-0.14, 0.65, local.y)) * relief.b;
    s.rough = mix(0.35, 0.72, layers);
    #endif
  } else {
    vec2 st = skin;
    if (seed < 0.47) st.x = 1.0 - st.x;
    vec2 uv;
    float layer;
    float cutoff;
    vec3 sunburn = mix(vec3(0.48,0.68,0.46), vec3(1.3,1.14,0.75), seed);
    if (kind == 0u) {
      // Three different clumps of fine blades, kept upright.
      if (seed < 0.48) uv = mix(vec2(0.20,0.893), vec2(0.477,0.730), st);
      else if (seed < 0.80) uv = mix(vec2(0.576,0.860), vec2(0.805,0.740), st);
      else uv = mix(vec2(0.237,0.997), vec2(0.488,0.893), st);
      layer = 10.0;
      cutoff = 0.28;
      sunburn *= mix(vec3(0.94,1.02,0.9),vec3(1.36,0.82,0.58),smoothstep(0.68,0.97,seed));
    } else if (kind == 1u) {
      if (seed < 0.54) uv = mix(vec2(0.08,0.939), vec2(0.24,0.109), st);
      else uv = mix(vec2(0.711,0.89), vec2(0.846,0.10), st);
      layer = 9.0;
      cutoff = 0.48;
      sunburn *= vec3(0.62,0.92,0.59);
    } else if (kind == 2u) {
      uv = mix(vec2(0.515,0.654), vec2(0.842,0.042), st);
      layer = 11.0;
      cutoff = 0.46;
      sunburn *= mix(vec3(0.66,0.83,0.91), vec3(2.42,0.66,0.29),smoothstep(0.72,0.94,seed));
    } else {
      uv = mix(vec2(0.707,0.730),vec2(0.939,0.394),st);
      layer = 12.0;
      cutoff = 0.47;
      sunburn = mix(vec3(0.66,0.21,0.098),vec3(1.40,0.66,0.26),seed);
    }
    vec4 leaf = texture(materials, vec3(uv, layer));
    float lod = max(0.0, log2(length(fwidth(uv)) * 1024.0));
    if (leaf.a < cutoff * mix(1.0,0.41,smoothstep(1.8,5.6,lod))) discard;
    vec3 green = leaf.rgb * leaf.rgb * sunburn;
    vec3 grey = vec3(dot(green, vec3(0.30, 0.59, 0.11)));
    s.tint = mix(grey, green, 0.63) * vec3(0.78,0.82,0.91);
    s.open = (kind == 3u) ? 0.75 : 0.28 + 0.68 * smoothstep(0.0,0.82,skin.y);
    s.rough = kind == 3u ? 0.43 : 0.64;
    s.stuff = kind == 3u ? 0.0 : 2.0;
  }
#else
  #ifndef OUTSIDE
  // The driver sees only the bonnet. Keep the whole shell in shadow passes.
  if (coat.w > 1.5 && local.z < 1.016) discard;
  #endif
  #ifndef CUT_ONLY
  float far = length(at);
  if (kind == 1u) ground(s, w, far);
  else if (kind == 2u) gravel(s, w, skin.x, skin.y, sqrt(colour.r) * 12.0 - 6.0, far);
  else if (kind == 3u) bodywork(s, local, normalize(face_local), extra > 0.5);
  else if (kind == 5u) {
    float ribs = 0.84 + 0.16 * sin(local.x * 524.0);
    s.glow = colour.rgb * extra * 40.0 * ribs;
    s.stuff = 4.0;
  }
  else if (kind == 11u) {
    // Moulded reflector and brake filament behind ribbed red glass.
    float ribs = 0.62 + 0.38 * abs(sin(local.x * 214.0) * cos(local.y * 270.0));
    if (extra > 0.9) {
      float hot = 1.0 - smoothstep(0.005,0.076,abs(skin.y-0.52)*0.16);
      s.glow = vec3(1.0,0.014,0.004) * (0.56 + 0.92 * hot + 7.5 * min(1.0,coat.w)) * ribs;
      s.stuff = 4.0;
    } else {
      s.tint *= ribs * 0.68;
      s.rough = 0.19;
    }
  }
  else if (kind == 12u) {
    float tens = floor(badge.w / 10.0);
    float ink = race_number((skin - vec2(0.04,0.038)) * vec2(4.4,1.53));
    ink += digit_ink((skin - vec2(0.54,0.038)) * vec2(4.4,1.53), 0.0);
    ink += digit_ink((skin - vec2(0.745,0.038)) * vec2(4.4,1.53), tens);
    // Small class numerals, two mounting screws and the registration dash.
    vec2 high = (skin - vec2(0.34,0.70)) / vec2(0.12,0.255);
    ink += digit_ink(high, 5.0) + digit_ink(high-vec2(1,0), 0.0) + digit_ink(high-vec2(2,0), tens);
    ink += inside(skin, vec2(0.51,0.36),vec2(0.036,0.014),0.008);
    ink += 1.0 - smoothstep(0.013,0.022,length(vec2(abs(skin.x-0.5)-0.36,(skin.y-0.82)*0.55)));
    vec3 plate = mix(vec3(0.87,0.88,0.78),vec3(0.009,0.04,0.026),min(1.0,ink));
    s.glow = plate * (0.36 + 0.39 * skin.y);
    s.stuff = 4.0;
  }
  else if (kind == 13u) {
    float label = wordmark(skin, int(extra*2.0+0.5));
    s.tint = mix(vec3(0.008),vec3(0.74),label);
    s.stuff = 0.3;
  }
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
    float tread = smoothstep(0.261, 0.274, r);
    float cut = max(line(abs(local.x), 0.035, 0.006), line(abs(local.x), 0.085, 0.005));
    s.open = 1.0 - 0.7 * cut * tread;
    s.tint = mix(vec3(0.020), vec3(0.028), tread) * (1.0 - 0.6 * cut * tread);
    float ring = line(r, 0.196, 0.0025) + line(r, 0.252, 0.002);
    s.tint += 0.02 * ring;
    float mark = inside(vec2(atan(local.y, local.z) * 0.29, r), vec2(0.0, 0.226), vec2(0.13, 0.009), 0.002)
      + inside(vec2(atan(-local.y, -local.z) * 0.29, r), vec2(0.0, 0.226), vec2(0.13, 0.009), 0.002);
    s.tint = mix(s.tint, vec3(0.076, 0.067, 0.049), mark * 0.8 * (1.0 - tread));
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
  else if (kind == 15u) {
    vec2 uv = skin + extra * 3.7;
    vec3 relief = material(uv, 5.0);
    s.tint = albedo(uv, 4.0) * vec3(0.77,0.74,0.61);
    s.n = normalize(s.n + (relief.xyx - 0.5) * 0.63);
    s.open = 0.71 * relief.b;
  }
  else if (kind == 16u) {
    vec2 p = skin + 0.08 * (extra - 0.5);
    float r = length(p);
    float a = atan(p.y,p.x);
    float grain = sin(r * (104.0 + extra * 63.0) + 2.8 * cos(a*3.0) * r);
    float cut = smoothstep(0.17,0.94,r) * smoothstep(0.998,1.0,cos(a*5.0+r*0.52));
    vec3 end = mix(vec3(0.16,0.079,0.028),vec3(0.45,0.273,0.125),extra);
    s.tint = mix(end,vec3(0.037,0.024,0.019),smoothstep(0.82,0.92,r));
    s.tint *= (0.79 + 0.11 * grain) * (1.0 - cut * 0.83);
    s.open = 0.76;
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
  out_tint = vec4(sqrt(s.tint), 1.0);
  out_face = vec4(s.n * 0.5 + 0.5, 0.495 * s.open + (kind == 1u ? 0.5 : 0.0));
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
