in vec3 at;
in vec3 local;
in vec3 facing;
in vec3 face_local;
in vec2 skin;
in vec4 colour;
flat in uvec4 made;
#if (!defined(OUTSIDE) && (defined(LEAF) || defined(FAR))) || (defined(SHADOW) && defined(LEAF))
flat in float crown;
#endif
in vec4 now;
in vec4 before;

uniform sampler2D grain;  // tarmac: slant, tone, height
uniform sampler2D spatter; // coverage, arrival, thickness, tone
uniform sampler2D ripples;
uniform vec2 wake_cells;
uniform sampler2D clouds; // four soft noises
vec3 material(vec2 uv, float layer) {
  return texture(materials, vec3(uv, layer)).rgb;
}
vec3 albedo(vec2 uv, float layer) {
  vec3 c = material(uv, layer);
  return c * c;
}
#ifdef CAR
uniform sampler2D instruments;
uniform vec2 tach;
uniform int driver; // 0 outside, 1 cabin, 2 live displays, 3 first photo sample
#ifdef MIRROR
// The road tiles keep world lighting relative to the main eye.
// Projected glass and lamp rays start below the local road plane.
uniform vec3 eye_offset;
vec3 incidence() { return normalize(at + eye_offset); }
#else
vec3 incidence() { return normalize(at); }
#endif
#endif
uniform sampler2D letters;
uniform sampler2D signs;
uniform sampler2D tree_tint;
uniform sampler2D tree_face;
uniform sampler2D chart;
uniform vec4 coat;   // the car's colour and stop filament output
uniform float reverse_flux;
uniform mat4 model;
#ifdef BONNET
uniform vec4 windscreen;
#endif
uniform vec4 sweep; // two blade angles, sweep fraction, course progress
uniform vec4 scuffs[6]; // start, end, height, paint removed
#ifdef AXLES
flat in vec4 casing;
#else
uniform vec4 casing;  // outer radius, section, clay and water
#endif
uniform vec4 condition; // wheel angle, mud on each side, lateral acceleration
uniform vec4 badge;  // the car's second colour; w: its number

#ifdef SHADOW
#define CUT_ONLY
#elif defined(MIRROR)
layout(location = 0) out vec4 light;
uniform samplerCube heaven;
uniform sampler2DArrayShadow shadows;
#else
layout(location = 0) out vec4 out_tint;   // colour, and how open it is
layout(location = 1) out vec4 out_face;   // folded normal, roughness, stuff
layout(location = 2) out vec2 out_drift;
#endif

struct Skin { vec3 tint; float open; vec3 n; float rough; float stuff; vec3 glow; };
// stuff: 0 to 1 metal, 2 +/- 0.4 leaf transmission, 3 + 0.375 x water on lacquer, 4 light (+ glass cover), 5 water, 6+ foil, 8+ plate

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
#ifdef HELMET_LIGHT
void helmet_light(inout Skin s,bool visor) {
  vec3 p = (at+(eye.xyz-model[3].xyz))*mat3(model);
  vec3 d = reflect(normalize(at),s.n)*mat3(model);
  float spread = max(s.rough*s.rough,0.44*length(fwidth(d)));
  float side = badge.w == 86.0 ? -1.0 : 1.0;
  vec4 pick;
  if (visor && driver >= 2 && dial_ray(p,d,side,spread,tach,badge.w==6.0,pick)) {
    // The shift lights are brighter than the displays. Give them
    // the full range and scale the LCDs by their emitted power.
    vec3 lcd = pick.w < 0.0 ? sqrt(pick.rgb)
      : textureLod(instruments,pick.xy,pick.z).rgb*(pick.w*sqrt(3.2/6.8));
    lcd *= sqrt(at_wheel(p,d,side,condition.x,spread));
    s.stuff = dial_colour(lcd);
    s.open = lcd.g;
  } else {
    float blur = clamp(0.52*spread,0.004,0.11);
    s.stuff = (visor ? 10.0 : 12.0)+transmission(p,d,blur);
  }
}
#endif

#ifndef CUT_ONLY
// The view from the paint and rear-view mirror is a fraction of
// the size of the road ahead. Sample the colour of the wheel paths,
// loose stone and banks there, leaving out subpixel grit and ripples.
#ifdef MIRROR
void ground(inout Skin s, vec3 w, float far) {
  s.tint = albedo(w.xz / 2.35,2.0) * vec3(0.82,1.08,0.83);
  s.tint *= mix(1.0,0.52,smoothstep(20.0,115.0,far));
  s.open = 0.62;
}
void gravel(inout Skin s, vec3 w, float left, float lap, float line_at, float far) {
  vec2 dirt = texture(clouds,w.xz * 0.033).rg;
  float path = abs(left - line_at * 0.69);
  float worn = 1.0 - smoothstep(0.06,0.42,abs(path-0.73));
  float verge = smoothstep(3.14,4.12,abs(left)+0.87*(dirt.g-0.5));
  vec3 stones = albedo(vec2(left/3.15,-lap*1294.0),0.0);
  vec3 mud = albedo(w.xz / 2.35,2.0);
  float grit = clamp(0.65+0.32*dirt.g-0.59*worn,0.0,1.0);
  vec3 road = mix(mix(vec3(0.056,0.040,0.024),mud,0.4),stones*vec3(0.77,0.7,0.61),grit);
  road *= (0.66+0.56*dirt.r)*(1.0-mood.x*(0.24+0.29*worn));
  s.tint = mix(road,mud*vec3(0.89,1.20,0.81),verge);
  s.open = mix(0.91,0.53,verge);
}
#else
void ground(inout Skin s, vec3 w, float far) {
  if (w.y > 105.0) {
    // Tall rock gullies and bands of darker conifers. World-space
    // coordinates keep outcrops still when the eye moves down the pass.
    vec2 wall = w.xz + vec2(0.31,-0.41)*w.y;
    vec4 bed = texture(clouds,wall/585.0);
    vec3 ribs = texture(clouds,(wall + 41.0*bed.xz)/205.0).rgb;
    float tree = 1.0 - smoothstep(430.0,770.0,w.y + 250.0*(bed.x-0.5));
    float stone = 1.0 - tree * smoothstep(0.25,0.76,s.n.y + 0.27*(ribs.g-0.42));
    vec3 shale = vec3(0.106,0.119,0.146) * (0.34 + 0.62*bed.g + 0.84*ribs.r);
    vec3 pine = vec3(0.014,0.042,0.036) * (0.41+0.93*bed.r);
    s.tint = mix(pine,shale,stone);
    s.n = normalize(s.n + vec3(ribs.r-0.5,bed.b-0.5,ribs.b-0.5)*0.43);
    s.open = mix(0.45,0.96,bed.z);
    s.rough = 0.93;
    return;
  }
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

// The die-away behind each crest fits inside its cell. Give every
// impact a new centre and filter the closely spaced crests across the
// footprint of the pixel, especially in grazing reflections.
vec2 rings(vec2 cell, mat2 footprint, float rate) {
  vec2 id = floor(cell);
  float phase = eye.w * rate + hash12(id);
  float age = fract(phase);
  float cycle = mod(floor(phase), rate * 1000.0);
  vec2 seed = id + vec2(cycle,-cycle*0.484375);
  vec2 origin = vec2(hash12(seed + 47.31),hash12(seed - 9.18));
  vec2 p = fract(cell) - 0.5 - (origin - 0.5) * 0.434;
  float r = length(p);
  vec2 dir = p / max(r,0.008);
  float size = hash12(seed - 27.1);
  float front = r - age * (0.209 + 0.061*size);
  float frequency = 91.0 + 29.0 * size;
  vec2 span = dir * footprint * frequency;
  float fade = exp(-dot(span,span)/16.0 - 379.0*front*front);
  float pulse = sin(front*frequency) * fade * (1.0 - age) * (0.045 + 0.039*size);
  // Thin whole impacts in drizzle. Keep radius and propagation speed
  // independent of rain rate when a car moves between two showers.
  pulse *= smoothstep(size-0.09,size+0.09,weather.x) * sqrt(max(weather.x,1.0));
  return dir * pulse * smoothstep(0.0,0.07,age) * (1.0-smoothstep(0.23,0.28,r));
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
  mat2 footprint = mat2(dFdx(w.xz),dFdy(w.xz));
  if (pool > 0.001 && far < 24.0) {
    vec2 rain = rings(w.xz * 2.08, footprint * 2.08, 1.83);
    #ifndef LOW_COST
    mat2 shift = mat2(0.8,0.6,-0.6,0.8);
    rain += 0.64 * (rings(shift * w.xz * 3.27, shift * footprint * 3.27, 2.76) * shift);
    #endif
    tilt += vec2(-rain.x,rain.y) * pool * (1.0 - smoothstep(12.0,24.0,far));

    // The tyre wake stores height, vertical speed and both surface
    // slopes. Project the wave onto the same irregular flooded areas
    // that drive tyre grip. No water sheen reaches the dry gravel.
    float cellSize = 32.0 / float(textureSize(ripples,0).x);
    vec2 centre = wake_cells*cellSize;
    vec2 q = (w.xz-centre)/32.0;
    float fade = 1.0 - smoothstep(0.39,0.49,max(abs(q.x),abs(q.y)));
    vec4 wake = textureLod(ripples,q+0.5,0.0) * (fade * pool);
    float agitated = min(1.0,length(wake.ba)*3.1 + abs(wake.g)*1.8);
    tilt += vec2(-wake.b,wake.a);
    rough += agitated*0.19;
    road += vec3(0.11,0.10,0.089) * (agitated + max(wake.r,0.0)*9.0);
  }

  // The water in the ruts reflects as a dielectric over dark soil.
  s.tint = mix(road, soil * vec3(0.89, 1.20, 0.81), verge);
  s.rough = mix(rough, 0.74, verge);
  tilt = mix(tilt, loam.xy - 0.5, verge);
  float calm = 1.0 - smoothstep(20.0, 115.0, far) * 0.76;
  s.n = bend(s.n, vec3(1.0, 0.0, 0.0), tilt * calm);
  s.open = mix(mix(0.54 + 0.46 * relief.b, 1.0, pool), loam.b * 0.68, verge);
  if (pool > 0.45 && verge < 0.5) s.stuff = 5.0;
}
#endif

// The text has two representations. Resolve the distance field for
// large glyphs and average true ink coverage below one texel. Estimate
// the gradient before wrapping between letter cells. Keep even the
// coarsest sample inside the glyph's own six by six mip tile.
vec2 imprint(float cell, vec2 st, vec2 dx, vec2 dy) {
  const vec2 grid = vec2(16.0,6.0);
  vec2 atlas = vec2(mod(cell,16.0), floor(cell/16.0));
  float width = max(length(dx),length(dy));
  float factor = min(0.84,(8.0/48.0)/max(width,0.0001));
  vec2 pad = vec2(0.5/48.0)*max(1.0,48.0*width*factor);
  vec2 uv = (atlas + clamp(st,pad,1.0-pad))/grid;
  vec2 ink = textureGrad(letters,uv,dx*factor/grid,dy*factor/grid).rg;
  float soft = clamp(width * 3.4,0.015,0.16);
  float nearInk = smoothstep(0.5-soft,0.5+soft,ink.r);
  float cover = mix(nearInk,ink.g,smoothstep(0.016,0.047,width));
  return vec2(cover * (1.0-smoothstep(0.56,1.5,width)),0.5-ink.r);
}

float transfer(float cell, vec2 st, vec2 dx, vec2 dy) {
  return imprint(cell,st,dx,dy).x;
}

// The AE86 hatch transfers use whole outlines, with a second
// channel carrying coverage for the distant car. The two rows of
// each pair have their own guard space up to the 4-texel mip.
float hatch_print(vec2 st, int which) {
  vec2 origin = which == 0 ? vec2(504,254) : which == 1 ? vec2(504,278) :
                which == 2 ? vec2(648,256) : vec2(648,280);
  vec2 span = which == 0 ? vec2(132,20) : which == 1 ? vec2(132,12) :
              which == 2 ? vec2(132,26) : which == 3 ? vec2(84.5,12) : vec2(100,9);
  vec2 p = (st-0.5)*vec2(span.x,-span.y);
  vec2 dx = dFdx(p), dy = dFdy(p);
  float footprint = max(length(dx),length(dy));
  float scale = min(1.0,4.0/max(footprint,0.001));
  // Leave two texels beyond the cut edge for bilinear filtering.
  vec2 texel = origin+clamp(p,-span*0.5-2.0,span*0.5+2.0);
  if (which == 4) {
    // Split only after taking derivatives. Each row has a clear
    // margin above and below it, even with mip filtering.
    float x = p.x+50.0;
    vec2 shift = x < 41.25 ? vec2(0,0) : x < 72.75 ? vec2(-42,16) : vec2(-73.5,32);
    texel = vec2(723.0+x,248.0+p.y)+shift;
  }
  vec2 uv = texel/vec2(768,288);
  vec2 ink = textureGrad(letters,uv,dx*scale/vec2(768,288),dy*scale/vec2(768,288)).rg;
  float aa = clamp(0.073*footprint,0.008,0.19);
  float cut = smoothstep(0.5-aa,0.5+aa,ink.r);
  float fade = 1.0-smoothstep(span.y*0.56,span.y*1.35,footprint);
  return mix(cut,ink.g,smoothstep(0.77,2.25,footprint))*fade;
}

// The other two channels of the lettering sheet carry the rally
// printing. All four edges of each tile are multiples of 16 texels.
// Take gradients before choosing a glyph, especially at the join
// between the two figures when the car passes the camera side-on.
float press_ink(vec2 origin, vec2 extent, vec2 p, vec2 dx, vec2 dy) {
  // Outside a printed tile there is no ink. A constant clamped
  // coordinate over a whole fragment quad can be undefined in
  // some anisotropic samplers. Integrate the long axis explicitly.
  vec2 edge = min(p,extent-p);
  if (min(edge.x,edge.y)<=0.0) return 0.0;
  const vec2 paper = vec2(768,288);
  vec2 u = dot(dx,dx)>dot(dy,dy) ? dx : dy;
  float span = max(0.001,length(u));
  float minor = abs(dx.x*dy.y-dy.x*dx.y)/span;
  float width = max(minor,span*0.34);
  float level = clamp(log2(max(1.0,width*0.52)),0.0,4.0);
  float pad = exp2(ceil(level))*0.5;
  float amount = smoothstep(1.4,2.1,span/max(1.0,minor));
  vec2 ink = vec2(0);
  int taps = amount > 0.0 ? 3 : 1;
  for (int i=0; i<taps; ++i) {
    vec2 sample_at = p + (float(i)-1.0)*u*(0.33333*amount);
    vec2 uv = (origin+clamp(sample_at,vec2(pad),extent-pad))/paper;
    ink += textureLod(letters,uv,level).ba;
  }
  ink /= float(taps);
  float aa = clamp(width*0.069,0.008,0.19);
  float cut = smoothstep(0.5-aa,0.5+aa,ink.x);
  return mix(cut,ink.y,smoothstep(0.8,2.4,width));
}

float race_number(vec2 p) {
  vec2 dx = dFdx(p), dy = dFdy(p);
  float tens = floor(badge.w*0.1);
  bool second = p.x >= 96.0;
  float n = second ? badge.w-10.0*tens : tens;
  vec2 origin = vec2(mod(n,8.0)*96.0,floor(n*0.125)*144.0);
  return press_ink(origin,vec2(96,144),p-vec2(second ? 96.0 : 0.0,0.0),dx,dy);
}

vec3 event_mark(vec2 p, vec3 night, vec3 white) {
  // The cut ridgeline and the title occupy two equal rectangles.
  vec2 origin = p.y < 70.0 ? vec2(480,144) : vec2(192,144);
  vec2 scale = vec2(288.0/116.0,144.0/58.0);
  vec2 q = vec2(p.x-9.0,p.y-(p.y<70.0 ? 11.0 : 73.0));
  float mark = press_ink(origin,vec2(288,144),q*scale,dFdx(p)*scale,dFdy(p)*scale);
  vec2 disc = p-vec2(50,34);
  float see = inside(disc,vec2(0),vec2(23.0),23.0);
  float rays = max(line(disc.y,2.0,1.0),line(disc.y,9.0,1.5));
  vec3 sun = mix(vec3(1.0,0.53,0.043),vec3(0.95,0.037,0.003),smoothstep(-22.0,16.0,disc.y));
  vec3 sky = mix(night,sun,see*(1.0-rays));
  return mix(sky,white,mark);
}

// The vinyl follows the door pressing. Keep it clear of the actual
// rubber strip and the window beading on each of the six shells.
void competition_panel(inout Skin s, vec3 q, float flank) {
  bool panda = badge.w == 86.0;
  bool trabi = badge.w == 6.0;
  bool golf = badge.w == 9.0;
  bool french = badge.w == 21.0;
  float centre = panda ? 0.716 : trabi ? 0.558 : golf ? 0.650 : french ? 0.678 : 0.642;
  float slope = panda ? -0.011 : trabi ? 0.0 : golf ? 0.014 : french ? -0.002 : -0.006;
  float high = panda ? 0.194 : trabi ? 0.238 : 0.228;
  float along = (trabi ? 0.258 : badge.w == 18.0 ? 0.280 : 0.107) - q.z;
  vec2 t = vec2(along*sign(q.x),centre+slope*q.z-q.y)/high;
  if (abs(t.x)>1.36 || abs(t.y)>0.68 || flank<0.7) return;
  vec2 p = t*144.0;
  float edge = box(p,vec2(0),vec2(172,72),4.3);
  float px = max(fwidth(edge),0.04);
  vec3 night = vec3(0.009,0.014,0.022);
  vec3 white = vec3(0.835,0.818,0.756);
  p += vec2(172,72);
  p.x += 0.135*(p.y-72.0);
  vec2 number = (p-vec2(239.5,72.0))*vec2(1.035,1.076)+vec2(96,72);
  float ink = race_number(number);
  vec3 crest = event_mark(p,night,white);
  float across = max(fwidth(p.x),0.1);
  vec3 paper = mix(white,vec3(0.006,0.007,0.009),ink);
  paper = mix(paper,vec3(0.87,0.055,0.009),filled(p.x-137.0,across));
  paper = mix(paper,vec3(1.0,0.47,0.032),filled(p.x-131.0,across));
  paper = mix(paper,crest,filled(p.x-128.0,across));
  float inside_edge = filled(edge+2.35,px);
  float mask = filled(edge,px);
  s.tint = mix(s.tint,mix(night,paper,inside_edge),mask);
  s.rough = mix(s.rough,0.251-0.048*ink,mask);
}

// Keep distinct front and rear hits apart. Where two marks overlap,
// favour the deeper cut. A clean patch never hides a scored one.
float coverage_at(vec4 scar, float z) {
  float edge = min(z-scar.x,scar.y-z);
  return scar.w * smoothstep(-0.25,0.07,edge);
}

float wordmark(vec2 st, int which);

// Track the nearest joint in metres. Its sign keeps the two lips
// distinct when a pixel straddles the opening. The second component
// is half the width of the press, including the dark recess.
void joint(inout vec2 edge, float sample_at, float centre, float width) {
  float d = sample_at-centre;
  if (width>0.0 && (edge.y==0.0 || abs(d)<abs(edge.x))) edge = vec2(d,width);
}

// Shallow outside radius followed by a steeper roll into the return.
// The millimetre-scale relief changes the normal of the paint only.
float rolled(float d, float width) {
  float t = clamp(1.0-(abs(d)-width)/0.0052,0.0,1.0);
  return -0.00121*t*t*t;
}

// Signed primitive of the roll from zero to d. Integrating a
// derivative over two axes needs one primitive of the height.
vec4 roll_area(vec4 d, float width) {
  vec4 t = clamp(1.0-(abs(d)-width)/0.0052,0.0,1.0);
  vec4 h = min(abs(d),vec4(width))+0.0013*(1.0-t*t*t*t);
  return -0.00121*sign(d)*h;
}

void shut_line(inout Skin s, vec2 edge) {
  // Switching to another joint can flip the sign at the midpoint.
  // Limit each derivative to the footprint on the actual panel.
  vec3 dx = dFdx(at), dy = dFdy(at);
  vec2 bound = 1.53*vec2(length(dx),length(dy));
  vec2 slope = clamp(vec2(dFdx(edge.x),dFdy(edge.x)),-bound,bound);
  float d = edge.x;
  float width = edge.y*0.68;
  float a = max(max(abs(slope.x),abs(slope.y)),0.000018);
  float b = min(abs(slope.x),abs(slope.y));
  float span = 0.5*(a+b);
  float centre = 0.5*(a-b);
  // A diagonal joint cuts triangles off the pixel corners. Integrate
  // the covered area at each edge, treating an axial cut as a strip.
  vec2 x = width+vec2(-d,d);
  vec2 z = max(vec2(0),span-abs(x));
  vec2 tail = mix(0.5*z*z/max(1.0e-14,a*b),0.5-abs(x)/a,step(abs(x),vec2(centre)));
  vec2 coverage = sign(x)*(0.5-tail);
  float gap = clamp(coverage.x+coverage.y,0.0,1.0);
#if defined(CAR) && !defined(OUTSIDE)
  if (abs(d)<width+0.0052+span && span<0.014 && width>0.0) {
    // Average the slope too. When one projected axis is tiny, use
    // the one-dimensional limit to avoid subtracting near equals.
    float fall;
    if (b<0.000048) {
      fall = (rolled(d+0.5*a,width)-rolled(d-0.5*a,width))/a;
    } else {
      vec4 h = roll_area(d+vec4(-span,-centre,centre,span),width);
      fall = ((h.x-h.y)+(h.w-h.z))/(a*b);
    }
    vec3 u = cross(dy,s.n);
    vec3 v = cross(s.n,dx);
    float det = dot(dx,u);
    vec3 grad = (u*slope.x+v*slope.y) * sign(det)/max(1.0e-10,abs(det));
    float near = (1.0-smoothstep(0.004,0.014,span))*smoothstep(0.0,0.001,width);
    s.n = normalize(s.n-grad*(fall*near));
    s.open *= 1.0-0.18*near*(1.0-smoothstep(width,width+0.003,abs(d)));
  }
#endif
  s.tint *= 1.0-0.93*gap;
  s.open *= 1.0-0.73*gap;
  s.rough = mix(s.rough,0.68,gap);
}

// The return runs continuously from the hinge just ahead of
// the backlight, down both pillars and over the flat tail panel.
void liftback_joint(inout vec2 edge, vec3 q) {
  float station = clamp((-q.z-0.848)/0.992,0.0,1.0);
  float hinge = q.z + 0.842 + 0.011*q.x*q.x;
  // Along the C pillar the cut follows the edge of the glass.
  // Across the rolled shoulder use a plane through both skins.
  // Its last 20 mm turn down beside the smoked lamp housing.
  float pillar = abs(q.x) - (0.538 + 0.185*station);
  float heel = q.y - 0.839;
  float corner = dot(vec2(abs(q.x)-0.691,q.z+1.895),vec2(0.888,0.46));
  corner -= 0.293*(heel + sqrt(heel*heel+0.00008));
  float run = mix(corner,pillar,smoothstep(0.975,1.076,q.y));
  vec2 d = vec2(hinge, run) + 0.022;
  float turn = min(max(d.x,d.y),0.0) + length(max(d,0.0)) - 0.022;
  joint(edge,turn,0.0,0.0026*smoothstep(0.816,0.829,q.y));
}

// The 205 shuts along the rolled outer corner of each pillar.
// Unroll in plan, then turn across the top at the roof hinge.
void peugeot_joint(inout vec2 edge, vec3 q) {
  float heel = clamp((0.882-q.y)/0.162,0.0,1.0);
  float crown = smoothstep(1.115,1.305,q.y);
  float rail = -1.084 + 0.851*(q.y-0.860) + 0.036*heel*heel*heel + 0.012*crown;
  float wing = (0.68*abs(q.x) + q.z - rail)*0.82;
  float hinge = q.z + 1.104 + 0.033*q.x*q.x;
  vec2 d = vec2(wing,hinge) + 0.018;
  float gap = min(max(d.x,d.y),0.0) + length(max(d,0.0)) - 0.018;
  joint(edge,gap,0.0,0.0022);
}

// Enamel, mouldings, panel joints and printed vinyl.
void bodywork(inout Skin s, vec3 q, vec3 m, bool panel) {
  bool panda = badge.w == 86.0;
  bool trabi = badge.w == 6.0;
  bool french = badge.w == 21.0;
  bool golf = badge.w == 9.0;
  bool munich = badge.w == 23.0;
  bool escort = badge.w == 18.0;
  float flank = abs(m.x);
  float side = abs(q.x);
  s.stuff = 3.0;
  s.rough = 0.158;
  // The ivory Trabant roof carries its own enamel colour.
  s.tint = !panel && made.w != 0u ? colour.rgb : coat.rgb;
  if ((trabi || escort || munich || golf || french) && panel && m.y < -0.93 && q.y < (escort ? 0.40 : 0.34)) {
    // Bituminous coating under the raised valances.
    s.tint = vec3(0.013,0.011,0.010);
    s.rough = 0.75;
    s.stuff = 0.02;
    s.open *= 0.37;
    return;
  }
  if (panel) {
    vec2 edge = vec2(1.0,0.0);
    float strip = 0.0;
    if (panda) {
      // Black below the thin body-colour rail. The wide vinyl
      // stripe continues from the tops of the rails into the arch.
      float belt = 0.558 - 0.011 * q.z;
      if (q.z < -1.63 && q.y > 0.816) liftback_joint(edge,q);
      strip = max(1.0 - smoothstep(belt-0.077,belt-0.073,q.y), line(q.y,belt,0.026));
      float quarter = smoothstep(1.318,1.462,-q.z);
      // Leave a narrow painted step under the rear swage. The
      // gasket follows the end of the lens and its 0.16 rake.
      strip = max(strip, quarter*(1.0-smoothstep(belt+0.013,belt+0.016,q.y)));
      float end = -q.z+0.16*(q.y-0.697);
      float seat = max(1.934-end,q.y-0.823);
      strip = max(strip,filled(seat,max(fwidth(seat),0.002)));
    }
    if (flank > 0.30) {
      if (skin.x > 0.0 && skin.y < 0.0) {
        // The shut line runs into the same B pillar as the door handle.
        float front = skin.x - (escort ? 0.018 : 0.075) * (1.0-smoothstep(0.23,0.78,q.y));
        float rear = skin.y + 0.013 * (1.0-smoothstep(0.23,0.66,q.y));
        if (trabi) {
          // The Duroplast skin flares slightly below the aluminium
          // strips, then drops straight down to the black sill.
          float flare = 1.0-smoothstep(0.474,0.916,q.y);
          front = skin.x+0.011*flare;
          rear = skin.y-0.003*flare;
        }
        if (panda) {
          // Carry the shuts over the side strip at the two angles
          // shown on BO-23, then curl in at the sill.
          float heel = max(0.465-q.y,0.0);
          front = skin.x+(0.008+0.04*(q.y-0.496))*(1.0-smoothstep(0.616,0.839,q.y))-0.96*heel*heel;
          rear = skin.y-(0.050+0.12*(q.y-0.510))*(1.0-smoothstep(0.604,0.866,q.y))+0.38*heel*heel;
        }
        // The Mk I door runs aft of the quarter-light post below
        // the sill. Its return leaves a narrow land behind the button.
        if (escort) rear -= 0.034*(1.0-smoothstep(0.847,0.942,q.y));
        if (munich) {
          // Follow the centre post into the handle recess. The
          // trailing edge curls forward as it meets the sill.
          float heel = 1.0-smoothstep(0.302,0.534,q.y);
          rear = skin.y-0.036+0.036*smoothstep(0.691,0.886,q.y)+0.072*heel;
          front = skin.x+0.016*smoothstep(0.581,0.852,q.y);
        }
        if (french) {
          float bottom = 1.0-smoothstep(0.319,0.489,q.y);
          rear = skin.y + 0.069*bottom - 0.018*smoothstep(0.54,0.72,q.y);
          front = skin.x - 0.056 - 0.053*smoothstep(0.69,0.841,q.y) - 0.018*bottom;
        }
        float bottom = trabi ? 0.298 : escort ? 0.296 : panda ? 0.259 : munich ? 0.311 : golf ? 0.284 : 0.307;
        float radius = trabi ? 0.004 : 0.036;
        float jamb = max(rear-q.z,q.z-front);
        if (trabi) {
          float sill = max(jamb,q.y-bottom);
          float aa = max(0.0002,0.5*fwidth(sill));
          float mask = 1.0-smoothstep(-aa,aa,sill);
          s.tint = mix(s.tint,vec3(0.012,0.011,0.010),mask);
          s.rough = mix(s.rough,0.45,mask);
          s.stuff = mix(s.stuff,0.1,mask);
        }
        vec2 corner = vec2(jamb,bottom-q.y) + radius;
        float seam = min(max(corner.x,corner.y),0.0) + length(max(corner,0.0)) - radius;
        joint(edge,seam,0.0,0.003);
      }
      if (panda && q.x < 0.0 && q.z < -1.42) {
        // The bottom of the filler door crosses the swage line.
        float lid = box(q.zy,vec2(-1.568,0.654),vec2(0.093,0.083),0.012);
        joint(edge,lid,0.0,0.0021);
        float inset = box(q.zy,vec2(-1.568,0.586),vec2(0.087,0.009),0.004);
        float inner = filled(lid,max(fwidth(lid),0.0008));
        strip = mix(strip,filled(inset,max(fwidth(inset),0.0008)),inner);
      }
      if (munich) {
        if (q.x < 0.0 && q.z < -1.43) {
          float cover = box(q.zy,vec2(-1.756,0.637),vec2(0.087,0.066),0.012);
          joint(edge,cover,0.0,0.0025);
        }
      }
      if (golf) {
        // Thin twin coachlines turn down with the pressed wing
        // above the front wheel of the first series.
        float key = q.y + 0.058*smoothstep(0.83,1.933,q.z);
        float belt = line(key,0.752,0.0045) + line(key,0.762,0.0017);
        strip = min(belt,1.0)*smoothstep(0.60,0.79,flank);
        if (q.x < 0.0 && q.z < -1.32) {
          float cover = box(q.zy,vec2(-1.548,0.827),vec2(0.077,0.061),0.019);
          joint(edge,cover,0.0,0.0026);
        }
      }
      if (escort) {
        // The broad RS band rises over the rear wing. The key line
        // stops at the rolled arches and resumes beyond each wheel.
        float lift = 0.018*smoothstep(0.32,1.08,-q.z);
        float drop = 0.023*smoothstep(1.47,1.89,q.z)
                   + 0.030*smoothstep(1.19,1.85,-q.z);
        float height = q.y - 0.010*q.z - lift + drop;
        float trim = box(vec2(q.z,height),vec2(0.009,0.578),vec2(1.849,0.086),0.046);
        float mark = max(1.0-smoothstep(-0.002,0.002,trim),line(trim,0.016,0.006));
        float offset = q.z - (q.z > 0.0 ? 1.389 : -1.011);
        float k = offset/0.3662;
        float cap = max(0.0,1.0-k*k);
        float lip = q.z > 0.0 ? 0.013*cap : (0.071-0.017*k)*cap*cap;
        float arch = length(vec2(offset,max(0.0,q.y-0.285+lip)));
        float cut = q.z > 0.0 ? 0.399 : 0.381;
        float field = smoothstep(cut-0.002,cut+0.002,arch);
        strip = mark * field * smoothstep(0.34,0.63,flank);
      }
      if (!panda && !trabi && !escort) {
        float belt = french ? 0.5035-0.011*q.z : munich ? 0.516-0.006*q.z : 0.486+0.004*q.z;
        if ((munich && abs(q.z-0.1185) < 0.931) || (golf && abs(q.z+0.051) < 0.894) || french) strip = max(strip,line(q.y,belt,french ? 0.048 : 0.026));
      }
    }
    if (trabi && q.z < -1.25) {
      // The boot shut line follows the rolled panel all the way
      // around the back of the fin.
      joint(edge,q.y,0.764,0.002*(1.0-smoothstep(0.52,0.59,side))*step(q.z,-1.56));
      // A shallow arc closes the lid just behind the curved backlight.
      float width = 0.574 + 0.012*smoothstep(0.779,0.88,q.y);
      float lid = box(vec2(q.x,q.z-0.153*q.x*q.x),vec2(0,-1.725),vec2(width,0.350),0.021);
      joint(edge,lid,0.0,0.0025*smoothstep(0.770,0.780,q.y)*(1.0-smoothstep(0.938,0.958,q.y)));
    }
    if (escort && q.z < -1.478 && q.y > 0.705) {
      // The boot opens across the rear face, then up both wings
      // and back across the scuttle just behind the ventilation slots.
      float lid = box(vec2(q.x,q.z),vec2(0,-1.784),vec2(0.624,0.280),0.041);
      joint(edge,lid,0.0,0.0026);
      joint(edge,q.y,0.711,0.003*step(q.z,-1.847)*step(side,0.624));
      // The blue or charcoal stripe runs behind the separate cast letters.
      if (q.z < -1.858) {
        float field = box(vec2(q.x,q.y),vec2(0,0.767-0.013*q.x*q.x),vec2(0.668,0.034),0.026);
        strip = max(1.0-smoothstep(-0.001,0.001,field),line(field,0.010,0.003));
      }
    }
    if (munich && q.z < -1.482 && q.y > 0.727) {
      float lid = box(vec2(q.x,q.z),vec2(0,-1.865),vec2(0.676,0.344),0.039);
      joint(edge,lid,0.0,0.003);
      joint(edge,q.y,0.740,0.003*step(q.z,-2.047)*step(side,0.681));
    }
    if (trabi && q.z > 1.608 && q.y < 0.658 && m.z > 0.4) {
      // The join between the front apron and wing enters the
      // headlamp surround just above the indicator gasket.
      float join_at = mix(0.582,0.590,smoothstep(0.476,0.649,q.y));
      joint(edge,side,join_at,0.00114*step(0.424,q.y));
    }
    if (golf && q.z > 0.734) {
      // The bonnet turns down over the grille. Keep the shut line
      // continuous onto the upright lip at each end of the opening.
      float seam = 0.674 + 0.028*smoothstep(0.79,1.87,q.z);
      float curl = 1.0-smoothstep(0.737,0.768,q.y);
      joint(edge,side,seam-0.017*curl,0.003*smoothstep(0.727,0.730,q.y));
      if (q.z > 1.922) joint(edge,side,0.703+0.12*(0.565-q.y),0.0026*step(0.493,q.y)*step(q.y,0.564));
    }
    if (golf && q.z > 1.80 && q.y < 0.430) {
      // The seam curves under the end of each narrow bumper and
      // separates the pressed lower intake from the front wing.
      float roll = smoothstep(0.236,0.368,q.y);
      joint(edge,side,0.657+0.016*roll,0.0025);
    }
    if (golf && q.z < -1.78) {
      // The GTI hatch closes on a deep rubber seal between the
      // rear lamps. At either end a much finer joint turns upwards.
      float h = clamp((q.y-0.734)/0.200,0.0,1.0);
      float sideCut = 0.469+h*(0.046+0.036*h);
      float lip = smoothstep(0.450,0.489,side);
      joint(edge,q.y,mix(0.7305,0.727,lip),mix(0.0081,0.0035,lip)*step(side,0.759));
      joint(edge,side,sideCut,0.003*step(0.727,q.y)*step(q.y,0.937));
      joint(edge,q.y,0.937,0.003*step(sideCut,side));
      joint(edge,q.y,0.596,0.0025*step(side,0.754));
    }
    if (french && q.z < -1.414 && q.y > 0.71) peugeot_joint(edge,q);
    if (m.y > 0.40 || (escort && q.z > 1.863 && q.y > 0.709 && side < 0.600)) {
      if (panda) {
        float seam = 0.687 - 0.010 * smoothstep(0.97,1.839,q.z);
        joint(edge,side,seam,0.0026*step(0.825,q.z)*step(q.z,1.839));
        joint(edge,q.z,2.024-0.017*q.x*q.x,0.0025*step(side,0.386));
      } else if (escort) {
        // The wing joint sweeps inwards to finish just above the lamp.
        // The vinyl border is separate, inset from the edge of the lid.
        float seam = 0.551+0.124*(1.0-smoothstep(1.123,1.885,q.z));
        float plenum = 0.988-0.245*side*side;
        joint(edge,side,seam,0.0028*step(plenum,q.z)*step(q.z,1.981));
        joint(edge,q.z,plenum,0.0024*step(side,seam)*step(0.833,q.y));
        joint(edge,side,0.413,0.0014*step(0.807,q.z)*step(q.z,plenum));
        if (q.z > plenum+0.002) {
          float radius = 0.435+0.058*(1.0-smoothstep(0.75,1.874,q.z));
          // Unroll the leading face to carry the border down the return.
          float roll = 0.75 * max(0.0,0.782-q.y);
          vec2 pos = vec2(q.x,q.z + 0.041*q.x*q.x + roll);
          float panel = box(pos,vec2(0.0,1.411),vec2(radius-0.034,0.613),0.067);
          float insert = box(pos,vec2(0.0,1.345),vec2(radius-0.060,0.544),0.058);
          float outline = max(line(panel,0.0,0.006),line(insert,0.0,0.004));
          strip = max(outline,step(panel,-0.016)*step(0.014,insert));
        }
      } else if (munich) {
        float seam = 0.711 - 0.041*smoothstep(1.038,2.071,q.z);
        joint(edge,side,seam,0.0028*step(0.908,q.z)*step(q.z,2.115-0.184*q.x*q.x));
        joint(edge,q.z,2.115-0.184*q.x*q.x,0.0026*step(side,0.670));
        float plenum = 1.074 - 0.128*q.x*q.x;
        joint(edge,q.z,plenum,0.003*step(side,0.715));
        float vent = box(vec2(side, q.z-plenum),vec2(0.427,-0.063),vec2(0.139,0.038),0.012);
        float spacing = side*93.0;
        float slot = 1.0-smoothstep(0.2,0.36,abs(fract(spacing)-0.5));
        slot = mix(slot,0.52,smoothstep(0.22,0.6,fwidth(spacing)));
        strip = max(strip, (1.0-smoothstep(-0.002,0.001,vent)) * (0.86+0.14*slot));
      } else if (golf && q.y > 0.63) {
        float seam = 0.674 + 0.028*smoothstep(0.79,1.87,q.z);
        float plenum = 0.976 - 0.135*q.x*q.x;
        float intake = box(vec2(side, q.z-plenum),vec2(0.355,-0.047),vec2(0.182,0.045),0.018);
        float slot = side*93.0;
        float lip = line(fract(slot),0.50,0.225);
        float grate = mix(lip,0.45,smoothstep(0.18,0.55,fwidth(slot)));
        strip = max(strip, (1.0-smoothstep(-0.005,0.001,intake))*(0.19+0.76*grate));
      } else if (french) {
        float seam = 0.663 - 0.027*smoothstep(0.696,1.683,q.z);
        float rim = 1.744 - 0.028*side*side - 0.052*pow(side/0.638,6.0);
        joint(edge,side,seam,0.0028*step(0.693,q.z)*step(q.z,rim));
        joint(edge,q.z,rim,0.0025*step(side,0.637));
      } else if (trabi) {
        // The narrow rear cut bends towards the headlamps at
        // both ends. The central jet sits on the bonnet ahead of it.
        float seam = mix(0.670,0.5915,smoothstep(0.82,1.674,q.z));
        float rear = 0.884 + 0.049*q.x*q.x;
        joint(edge,side,seam,0.003*step(rear,q.z)*step(q.z,1.685));
        joint(edge,q.z,rear,0.0023*step(side,seam)*step(0.874,q.y));
      } else {
        joint(edge,side + 0.049 * smoothstep(1.0, 2.0, q.z),0.657,0.003 * step(0.84,q.z));
        joint(edge,q.z,1.98 - 0.11*q.x*q.x,0.004 * step(side,0.61));
      }
    }
    s.tint = mix(s.tint, panda || escort || trabi ? badge.rgb : vec3(0.012),strip);
    // Oval country mark. The two mouldings on the right are cast with the boot.
    if (trabi && q.z < -1.558 && q.y < 0.767 && q.y > 0.521 && q.x > 0.232) {
      vec2 st = vec2(0.433-q.x,q.y-0.616);
      float oval = length(st/vec2(0.090,0.055));
      float aa = max(fwidth(oval),0.015);
      float ink = wordmark(st/vec2(0.126,0.056)+0.5,10)*step(abs(st.y),0.028)*step(abs(st.x),0.063);
      vec3 mark = vec3(0.71,0.73,0.69)*(1.0-0.95*max(ink,line(oval,0.91,0.03)));
      s.tint = mix(s.tint,mark,1.0-smoothstep(1.0-aa,1.0+aa,oval));
    }
    if (panda && q.z < -1.84 && q.y >= 0.821) {
      // Positions follow the crease above the lamps, with the
      // smaller engine lettering aligned at the foot of APEX.
      bool left = q.x > 0.0;
      bool apex = left && side > 0.473;
      vec2 size = apex ? vec2(0.158,0.025) : left ? vec2(0.172,0.015) : vec2(0.185,0.033);
      float x = apex ? 0.557-side : left ? 0.381-side : side-0.504;
      float y = q.y - (left && !apex ? 0.847 : 0.852);
      vec2 st = vec2(x,y)/size;
      if (all(lessThan(abs(st),vec2(0.514,0.63)))) {
        float ink = hatch_print(st+0.5,apex ? 0 : left ? 1 : 2);
        s.tint = mix(s.tint,vec3(0.014),ink);
        s.rough = mix(s.rough,0.296,ink);
      }
    }
    if (french) {
      float belt = 0.5035-0.011*q.z;
      float lip = line(q.y, belt, 0.007) * smoothstep(0.40,0.70,flank);
      s.tint = mix(s.tint,vec3(0.41,0.015,0.012),lip);
    }
    competition_panel(s,q,flank);
    shut_line(s,edge);
  } else if (golf && q.z < -1.417 && q.y >= 0.936) {
    // The early hatch wears a dark film around the window. Leave a
    // narrow painted edge where it opens between the two rear pillars.
    float h = clamp((q.y-0.944)/0.389,0.0,1.0);
    float band = mix(0.671,0.508,h);
    float corner = box(vec2(side-band,q.y),vec2(-0.38,1.180),vec2(0.38,0.228),0.030);
    float mask = 1.0-smoothstep(-0.002,0.002,corner);
    s.tint = mix(s.tint,vec3(0.010,0.010,0.012),mask);
    s.rough = mix(s.rough,0.34,mask);
    vec2 edge = vec2(1.0,0.0);
    joint(edge,side,0.728-0.138*h,0.003);
    shut_line(s,edge);
  } else if (french && q.y > 0.71 && q.z < -1.07) {
    vec2 edge = vec2(1.0,0.0);
    peugeot_joint(edge,q);
    shut_line(s,edge);
  } else if (panda && q.y > 0.816 && q.z < -0.75) {
    vec2 edge = vec2(1.0,0.0);
    liftback_joint(edge,q);
    shut_line(s,edge);
  } else if (panda && side > 0.53 && q.y > 0.825 && q.z < 0.81) {
    // Continue the door gaps from the wing and the quarter panel
    // over the glass. The top has a larger radius at the A pillar.
    float height = clamp((q.y-0.873)/0.423,0.0,1.0);
    float rear = mix(-0.523,-0.447,height);
    float front = 0.739 - 1.413*max(0.0,q.y-0.848);
    float radius = q.z > -0.15 ? 0.036 : 0.008;
    vec2 d = vec2(max(rear-q.z,(q.z-front)*0.578),q.y-1.296+0.032*(q.z+0.447)) + radius;
    float turn = min(max(d.x,d.y),0.0) + length(max(d,0.0)) - radius;
    vec2 edge = vec2(1.0,0.0);
    joint(edge,turn,0.0,0.0027);
    shut_line(s,edge);
  } else if (panda && side > 0.72 && abs(q.z+0.674) < 0.064) {
    // Small black transfer on the painted rear section of the rail.
    vec2 uv = vec2(-sign(q.x)*(q.z+0.674),q.y-0.504+0.011*q.z) / vec2(0.118,0.023)+0.5;
    if (all(lessThan(abs(uv-0.5),vec2(0.5)))) {
      s.tint = mix(s.tint,vec3(0.014),hatch_print(uv,2));
    }
  }
#if defined(CAR) && !defined(OUTSIDE)
  float distance_to_eye = length(at);
  if (distance_to_eye < 10.0) {
    float px = max(0.00006,0.29*length(fwidth(q)));
    vec4 wet = panel_water(q,m,badge.w,sweep.w,px);
    wet *= 1.0-smoothstep(4.0,10.0,distance_to_eye);
    s.n = normalize(s.n + mat3(model)*wet.xyz*0.81);
    s.rough = mix(s.rough,0.084,wet.w);
    s.stuff += 0.375*clamp(wet.w,0.0,1.0);
  }
#endif
}

// Continue the same impacts over paint, bumper inserts, lamp units
// and plates. Work in body coordinates before the car's pose is applied.
void deposits(inout Skin s, vec3 q, float flank, bool lens, bool panel) {
  bool trabi = badge.w == 6.0;
  bool french = badge.w == 21.0;
  bool golf = badge.w == 9.0;
  bool munich = badge.w == 23.0;
  bool escort = badge.w == 18.0;
  float side = abs(q.x);
  // Wrap the mud around the two rear corners. Projecting each side
  // separately from the boot would split a droplet at the shut line.
  float coat_mud = mix(condition.z, condition.y, smoothstep(-0.15,0.15,q.x));
  float axle = trabi ? 1.01 : munich ? 1.285 : golf ? 1.2375 : french ? 1.210 : 1.2;
  float end = trabi ? 1.755 : munich ? 2.1625 : golf ? 1.9925 :
              french ? 1.8525 : escort ? 1.992 : 2.1025;
  float width = trabi ? 1.505 : munich ? 1.645 : golf ? 1.680 :
                french ? 1.572 : escort ? 1.608 : 1.625;
  // Spray starts at each wheel, while the texture wraps at the
  // bumpers. Subtract the same axle midpoint as the body press.
  float station = q.z - (trabi ? 0.175 : munich ? 0.1185 : golf ? -0.051 :
                          french ? -0.0375 : escort ? 0.189 : 0.0675);
  float strip_x = sign(q.x) * (mix(side,width-side,smoothstep(-axle,axle,station)) + q.z + end);
  vec2 uv = vec2(strip_x, q.y + 0.21*abs(strip_x));
  vec3 grainy = texture(grain, uv * vec2(2.6, 3.2)).bga;
  vec4 spray = texture(clouds, uv * vec2(0.37,0.81));
  // The film is deepest immediately behind each arch. A few faster
  // flecks reach the window line before the sill is fully covered.
  float rear = 1.0 - smoothstep(0.09,0.54,abs(station+axle+0.58));
  float front = 1.0 - smoothstep(0.14,0.95,abs(station-axle+0.69));
  float apron = smoothstep(end-0.45,end-0.08,-q.z);
  float fan = max(rear,front) * smoothstep(0.0,0.49,flank);
  float height = q.y - 0.29*fan - 0.10*apron;
  // The front face is sheltered from the tyres. It catches a much
  // lighter mist from other cars, as do the polished lamp lenses.
  float nose_zone = smoothstep(end-0.60, end-0.20, q.z);
  float shield = (1.0-0.61*nose_zone)*(lens ? 0.58 : 1.0);
  float coverage = 0.22 + 0.53*coat_mud - height + 0.28*(spray.g - 0.46);
  float dust = 0.71 * grainy.z + 0.28 * spray.b;
  float speck = smoothstep(0.22,0.43,coverage + dust - 0.29);
  float stain = (speck + 0.34*smoothstep(-0.37,0.27,coverage))*smoothstep(0.02,0.51,coat_mud);
  float film = clamp(stain*0.52,0.0,0.68)*shield;
  vec3 umber = mix(vec3(0.041,0.023,0.014),vec3(0.147,0.093,0.053),spray.g)*(0.47+grainy.r);
  s.tint = mix(s.tint, umber, film);
  s.n = normalize(s.n + (grainy.xyy-0.5)*0.20*film);
  s.rough = mix(s.rough,0.69-0.13*spray.g,film);
  // Each clump and the droplets shed from it arrive together. Divide
  // by coverage after filtering, keeping the birth threshold and
  // tone of isolated specks independent of their projected size.
  vec4 hit = texture(spatter,uv*vec2(0.87,1.08)+badge.w*vec2(0.618,0.215));
  float area = max(hit.r,0.001);
  float caught = 1.38*(coat_mud-0.02) + 0.18*fan + 0.11*apron;
  float order = 0.93*hit.g/area + 0.75*(height-0.35);
  float spread = smoothstep(-0.04,0.045,caught-order)*smoothstep(0.02,0.12,coat_mud);
  spread *= 1.0-smoothstep(0.61,0.92,height-0.12*coat_mud + 0.17*(spray.b-0.5));
  spread *= shield;
  float clay = spread*hit.r;
  float value = hit.a/area;
  vec3 earth = mix(vec3(0.018,0.010,0.006),vec3(0.255,0.147,0.068),value*value);
  s.tint = mix(s.tint, earth*(0.78+0.43*grainy.x),clay);
  s.rough = mix(s.rough,0.55+0.14*value-0.11*weather.x,clay);
  s.n = nap(at*1000.0,s.n,1.72*spread*hit.b);
  float dirt = clay + (1.0-clay)*film;
  if (s.stuff == 4.0) {
    // Translucent spots on the lit face attenuate brake light and
    // tail light together. Preserve a little scatter at their edges.
    s.glow = s.glow*(1.0-0.94*dirt) + earth*dirt*0.21;
    return;
  }
  if (dirt > 0.60 && s.stuff < 8.0) s.stuff = 0.0;
  if (!panel) return;
  vec4 scar = q.x > 0.0 ? scuffs[0] : scuffs[3];
  vec4 nose = q.x > 0.0 ? scuffs[1] : scuffs[4];
  vec4 tail = q.x > 0.0 ? scuffs[2] : scuffs[5];
  if (coverage_at(nose,q.z)>coverage_at(scar,q.z)) scar = nose;
  if (coverage_at(tail,q.z)>coverage_at(scar,q.z)) scar = tail;
  if (scar.w > 0.001 && flank > 0.25) {
    // The two raised ribs polish off streaks of mud, then cut into
    // the finish. Broken ends and thin lines follow the slide.
    float span = min(q.z-scar.x,scar.y-q.z);
    float y = q.y - scar.z - 0.013*q.z + 0.004*(spray.g-0.5);
    vec3 cut = texture(clouds,vec2(q.z*0.36+1.6,y*18.7)).rgb;
    float pressure = smoothstep(-0.15,0.12,span + (cut.g-0.5)*0.46)
      * smoothstep(0.25,0.76,flank) * sqrt(scar.w);
    float ridge = abs(y)-0.098;
    float width = 0.023 + 0.042 * scar.w;
    float band = 1.0-smoothstep(0.0,width,abs(ridge) + 0.054*(cut.b-0.52));
    // Fine grooves sit in the wider abrasion. Soften them according
    // to their projected width and break them up along the door.
    float pixel = max(0.0015,fwidth(y));
    float dist = min(abs(ridge-0.014),abs(ridge+0.006)) + 0.002*(grainy.r-0.5);
    float groove = (1.0-smoothstep(0.001,0.0027+pixel,dist)) * min(1.0,0.005/pixel);
    groove *= smoothstep(0.22,0.62,cut.r-0.22*grainy.b);
    float streak = pressure * max(band * smoothstep(0.18,0.46,cut.g),groove);
    float raw = max(groove,smoothstep(0.53,0.70,cut.r*0.89+grainy.b*0.21));
    vec3 exposed = mix(vec3(0.014,0.012,0.009),vec3(0.59,0.55,0.51),raw);
    if (trabi) exposed = mix(vec3(0.067,0.034,0.013),vec3(0.34,0.20,0.093),raw);
    s.tint = mix(s.tint,exposed,streak * (0.50 + 0.49*scar.w));
    s.rough = mix(s.rough,0.67-raw*0.43,streak);
    s.n = normalize(s.n + vec3(0,(cut.g-0.5)*0.34*streak,0));
    if (streak > 0.6) s.stuff = trabi ? 0.0 : raw*0.79;
  }
}

// Lettering on the rear hatch. Reuse the game's distance field font.
float wordmark(vec2 st, int which) {
  const int text[90] = int[](
    84,82,85,69,78,79,                                   //  0 TRUENO
    84,79,89,79,84,65,                                   //  1 TOYOTA
    84,87,73,78,32,67,65,77,                             //  2 TWIN CAM
    51,50,53,73,                                         //  3 325I
    71,84,73,                                            //  4 GTI
    82,83,50,48,48,48,                                   //  5 RS2000
    50,48,53,                                            //  6 205
    71,79,76,70,                                         //  7 GOLF
    49,46,54,                                            //  8 1.6
    65,80,69,88,32,84,87,73,78,32,67,65,77,32,49,54,     //  9 APEX TWIN CAM 16
    68,68,82,                                            // 10 DDR
    80,69,85,71,69,79,84,                                // 11 PEUGEOT
    70,32,79,32,82,32,68,                                // 12 F O R D
    65,80,69,88,                                         // 13 APEX
    86,79,76,75,83,87,65,71,69,78                        // 14 VOLKSWAGEN
  );
  const int offset[16] = int[](0,6,12,20,24,27,33,36,40,43,59,62,69,76,80,90);
  int start = offset[which];
  float cells = float(offset[which+1]-start);
  vec2 p = vec2(st.x * cells, 1.0 - st.y);
  float cell = float(text[start + int(clamp(floor(p.x),0.0,cells-1.0))] - 32);
  return transfer(cell,vec2(fract(p.x),p.y), dFdx(p), dFdy(p));
}

// The early GTI has red outlines on black, drawn here in mm.
// The lower insert is shorter on the side with the filler cap.
float quarter_print(vec2 st, bool upper, bool filler) {
  float width = upper ? 200.0 : filler ? 196.0 : 258.0;
  vec2 p = (st-0.5)*vec2(width,48.0);
  p.x -= upper ? 5.0 : filler ? 5.0 : -33.0;
  p.x -= 0.19*p.y;
  float span = max(length(dFdx(p)),length(dFdy(p)));
  float outline;
  if (upper) {
    float one = box(p,vec2(-52,0),vec2(12,15),0.7);
    float dot6 = box(p,vec2(-28,-9),vec2(10,6),0.7);
    float six = box(p,vec2(25,0),vec2(40,15),8.0);
    float gap = box(p,vec2(43,5),vec2(31,2.4),2.3);
    float eye = box(p,vec2(24,-6),vec2(13,2.6),2.2);
    outline = min(min(abs(one),abs(dot6)),abs(max(six,-min(gap,eye))));
  } else {
    float g = box(p,vec2(-42,0),vec2(37,16),7.0);
    float cutout = min(box(p,vec2(-24,5),vec2(29,3),2.0),
                       box(p,vec2(-41,0),vec2(12,8),2.3));
    float t = min(box(p,vec2(25,13),vec2(28,3),0.6),
                  box(p,vec2(24,-2),vec2(13,14),0.6));
    float i = box(p,vec2(67,0),vec2(12,16),0.7);
    outline = min(abs(max(g,-cutout)),min(abs(t),abs(i)));
  }
  // Integrate the narrow line over a pixel before it disappears.
  float halfPixel = max(0.08,0.54*span);
  float covered = min(0.86,outline+halfPixel)-max(-0.86,outline-halfPixel);
  return max(0.0,covered)/(2.0*halfPixel)*(1.0-smoothstep(12.0,37.0,span));
}

// The dark print on the removable 14 inch wheel cap rotates with the
// casting. Work in letter widths so the two round counters stay round.
float hub_print(vec2 uv) {
  vec2 p = (uv - 0.5) * vec2(6.6,1.63);
  float span = max(length(dFdx(p)),length(dFdy(p)));
  vec2 q = vec2(abs(p.x+0.5)-1.0,p.y);
  float ring = abs(length(q)-0.335)-0.117;
  q = vec2(abs(p.x+0.5)-2.0,p.y);
  float tee = min(box(q,vec2(0,0.33),vec2(0.437,0.103),0.012),
                  box(q,vec2(0,-0.05),vec2(0.128,0.38),0.012));
  q = vec2(abs(p.x+0.5),p.y);
  float fork = max(abs(q.x*0.81-0.59*q.y-0.069)-0.111,abs(q.y-0.22)-0.21);
  float stem = box(q,vec2(0,-0.204),vec2(0.117,0.226),0.012);
  q = vec2(abs(p.x-2.5),p.y);
  float leg = max(abs(q.x+q.y*0.414-0.187)-0.112,abs(q.y)-0.43);
  float bar = box(q,vec2(0,-0.153),vec2(0.186,0.077),0.014);
  float d = min(min(tee,ring), min(min(fork,stem),min(leg,bar)));
  return filled(d,max(span,0.013))*(1.0-smoothstep(0.78,1.88,span));
}

// Raised lettering on the outboard wall. Char codes and the signed
// distance field are shared with the hatch badges. Size follows section.
float tyre_letters(float radius, float gap, float angle, float pixel) {
  if (local.x < 0.0 || gap < 0.036 || gap > 0.083 || pixel > 0.004) return 0.0;
  bool size = local.y > 0.0;
  float a = size ? angle : atan(local.z, -local.y);
  // Both rows read clockwise with the tops of the letters towards
  // the tread. The half-turn above has already reversed the baseline.
  vec2 p = vec2(a * radius / 0.014 + (size ? 5.0 : 3.0),
                (gap - 0.059) / 0.028 + 0.5);
  if (p.y < 0.0 || p.y > 1.0 || p.x < 0.0 || p.x >= (size ? 10.0 : 6.0)) return 0.0;
  int width = int(casing.y * 1000.0 + 0.5);
  int aspect = width < 170 ? 80 : width == 195 ? 65 : 60;
  int inch = width < 170 ? 13 : 14;
  int digits[10] = int[](49,48+width/10%10,53,47,48+aspect/10,48+aspect%10,32,82,49,48+inch%10);
  const int typeface[6] = int[](82,65,68,73,65,76);
  int slot = int(p.x);
  float cell = float((size ? digits[slot] : typeface[min(5,slot)])-32);
  return transfer(cell,vec2(fract(p.x),p.y),dFdx(p),dFdy(p))
         * (1.0-smoothstep(0.0016,0.004,pixel));
}

void tyre(inout Skin s) {
  float r = length(local.yz);
  float gap = casing.x-r;
  float tread = 1.0-smoothstep(0.009,0.035,gap);
  float a = atan(-local.z,local.y);
  float pixel = length(fwidth(local))*0.66;
  float fine = 1.0 - smoothstep(0.002,0.012,pixel);
  float x = 2.0*local.x/casing.y;
  float turns = a*(68.0/6.2831853);
  float aa = clamp(pixel*20.0,0.012,0.32);
  vec2 gaps = tread_pattern(x,turns,aa,clamp(pixel*5.7,0.007,0.25),fine);
  float recess = max(gaps.x,gaps.y)*tread;
  float relief = recess*0.0026;
  if (skin.y < -0.5) {
    // At close range the channels have walls. Only the narrow
    // transverse sipe still needs a change to the shading normal.
    float pitch = turns+0.84*abs(x)-0.17*sign(x);
    float slit = 0.5-abs(fract(pitch)-0.5);
    float cut = (1.0-smoothstep(0.021-aa,0.021+aa,slit))*fine*tread;
    float bed = smoothstep(0.00015,0.0068,skin.x)*(1.0-smoothstep(0.0162,0.026,gap));
    recess = max(bed,cut);
    relief = cut*(1.0-bed)*0.00088;
  }
  float band = line(gap,0.033,0.0014)+line(gap,0.039,0.0007)+line(gap,0.080,0.0013);
  float ribs = 0.5+0.5*sin(252.0*a + 119.0*gap);
  float pattern = ribs * smoothstep(0.74,0.87,abs(sin(a))) * line(gap,0.059,0.013);
  float label = tyre_letters(r,gap,a,pixel);
  float raised = (0.32*band + 0.17*pattern)*fine+label;
  // Small-scale changes to the normal across the lips of the grooves
  // and the embossed characters stay aligned with the spinning carcass.
  float emboss = raised*0.00063 - relief;
  vec3 dx = dFdx(at), dy = dFdy(at);
  vec3 tx = cross(dy,s.n), ty = cross(s.n,dx);
  float det = dot(dx,tx);
  vec3 grad = dFdx(emboss)*tx + dFdy(emboss)*ty;
  s.n = normalize(s.n - sign(det)*fine*grad/max(abs(det),1.0e-8));
  vec3 soil = texture(grain, local.zy*1.73+local.x*vec2(3.21,1.96)).bga;
  float clay = casing.z;
  float film = casing.w;
  float packed_in = smoothstep(0.52,1.15,soil.z*0.66 + clay*(0.62+0.31*recess)
                    + (condition.y+condition.z)*0.103);
  float mud = packed_in * (0.34 + 0.66*smoothstep(0.0,0.39,clay));
  s.open = 1.0-(0.64-0.35*mud)*recess;
  s.tint = vec3(0.021+0.008*tread+0.018*raised) * (0.88+0.24*soil.g)
         * (1.0-0.54*recess) * (1.0-0.34*film);
  s.tint = mix(s.tint,vec3(0.116,0.073,0.041)*(0.57+soil.r),mud);
  s.rough = mix(0.57,0.235,film) + (0.168-0.08*film)*mud - 0.066*raised;
}
#endif

#if !defined(CAR) && !defined(STAND) && !defined(SHADOW)
void delineator(inout Skin s, vec3 w);
void catseye(inout Skin s);
#endif
#if defined(CAR) && !defined(SHADOW)
void registration(inout Skin s);
#endif

#ifdef LEAF
// Use a 1024-texel branch as the reference for both texture sizes.
// Anisotropic filtering resolves across the narrow axis of a footprint.
float branch_level() {
  vec2 x = dFdx(skin), y = dFdy(skin);
  float a = dot(x,x), b = dot(y,y);
  float area = max(a,b);
  #ifndef LOW_COST
  area = max(area/64.0,min(a,b));
  #endif
  return 10.0 + 0.5*log2(max(area,1e-8));
}
// Fit to the coverage of the grown sprays (about 24% fir and 27%
// cherry). The gaps only start to vanish in the last few levels.
// Avoid closing them up when several needles land in one pixel.
float bough_cut(float level, bool fir) {
  float spread = clamp(level-7.0,0.0,2.0);
  if (!fir) return mix(0.466,0.517,smoothstep(0.0,2.8,level)) - 0.119*spread;
  float limit = mix(0.429,0.498,smoothstep(0.0,2.1,level));
  #ifdef LOW_COST
  limit += 0.014;
  #endif
  return limit - 0.037*smoothstep(6.0,7.0,level) - 0.106*spread;
}
#endif

#if defined(LEAF) && !defined(SHADOW) && !defined(MIRROR)
// Recover the changing span of the branch from its actual position
// after growth, wind and instance rotation. Keep the rounded canopy
// normal as the average, even on a near-vertical fan.
vec3 twig_axis() {
  vec2 dx = dFdx(skin), dy = dFdy(skin);
  return (dFdx(at)*dy.y - dFdy(at)*dx.y) * sign(dx.x*dy.y - dx.y*dy.x);
}

// The second sheet carries small slopes in the two directions of the
// growing twig, plus the fraction of backlight admitted by the blade.
// Average with the original coverage. Opposing folds cancel in a mip.
void veins(inout Skin s, vec4 detail, vec3 axis, float level) {
  vec3 sheet = detail.rgb / max(0.18,detail.a);
  vec2 slope = (sheet.xy-0.5)/0.44;
  vec3 edge = cross(s.n,axis);
  vec3 b = edge * inversesqrt(max(dot(edge,edge),1e-24));
  vec3 t = cross(b,s.n);
  float near = 1.0-smoothstep(4.0,7.5,level);
  s.n = normalize(s.n + 1.27*near*(t*slope.x + b*slope.y));
  // A nearly uniform orientation on a wet, exposed leaf can catch
  // a narrow reflection. A whole crown has a much broader response.
  float gloss = near * clamp(dot(slope,slope)*1.62,0.0,1.0);
  s.rough = mix(s.rough,0.37,gloss);
  s.stuff = 2.0 + near*0.79*(clamp(sheet.z,0.0,1.0)-0.5);
  s.open = clamp(s.open*(1.0 + near*0.23*slope.y),0.0,1.0);
}
#endif

// A few cool green crowns among trees turning gold and copper.
// The same tree keeps its tint across the distance transition.
vec3 fall_colour(vec3 tint, float seed) {
  float yellow = smoothstep(0.19,0.61,seed);
  float umber = smoothstep(0.62,0.95,seed);
  float light = dot(tint,vec3(0.30,0.64,0.06));
  vec3 gold = mix(vec3(2.31,1.10,0.13),vec3(1.94,0.46,0.095),umber);
  return mix(tint*vec3(0.83,1.03,0.90),light*gold,yellow*0.89);
}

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
  #if defined(CAR) && defined(MIRROR)
  // The driving mirrors and wet-road tiles see the light shell.
  // Its windows blend over the seated crew after the opaque pass.
  if(kind==4u) {
    vec3 incoming = incidence();
    float nv = min(abs(dot(s.n,incoming)),1.0);
    bool hatch = made.w==128u;
    float f = mix(hatch ? 0.04258 : 0.062,1.0,pow(1.0-nv,5.0));
    if(hatch) f = 2.0*f/(1.0+f);
    vec3 dir = reflect(incoming,s.n);
    vec3 sky = textureLod(heaven,dir,2.4).rgb;
    float open = smoothstep(0.06,0.65,dir.y);
    vec3 forest = from_above(s.n)*vec3(0.075,0.102,0.089);
    float opacity = min(0.94,(hatch ? 0.425 : 0.314)+f);
    vec3 reflected = mix(forest,sky,open)*f/opacity+vec3(0.004,0.011,0.016);
    light = vec4(reflected,opacity);
    return;
  }
  #endif
  vec3 lens_at = local;
  vec2 pattern = skin;
  #if defined(CAR) && !defined(OUTSIDE)
  bool lens = kind == 11u || kind == 30u || kind == 21u;
  bool shell = lens || kind == 12u || kind == 39u || kind == 3u || kind == 9u;
  vec4 mark = vec4(0.0);
  float grit = 0.0;
  float px = max(0.00007,0.55*length(fwidth(local)));
  if (shell && mark_count > 0) {
    vec2 uv = local.xz+local.y*vec2(0.61,0.83);
    vec2 soil = texture(grain,uv*3.6).ba;
    vec2 cloud = texture(clouds,uv*5.4).gr;
    grit = 0.66*(soil.r-0.44)+0.51*(soil.g-0.38)+0.76*(cloud.x-0.5)+0.28*(cloud.y-0.5);
    mark = splashes(local,normalize(face_local),px,grit);
  }
  float lens_light = 1.0;
  float lens_water = 0.0;
  if (lens && dot(at,at) < 121.0) {
    vec3 n = normalize(face_local);
    vec4 wet = panel_water(local,n,badge.w,sweep.w,0.55*px);
    wet *= 1.0-smoothstep(5.0,11.0,length(at));
    vec3 moist = nap(at*1000.0,s.n,mark.b);
    moist = normalize(moist + mat3(model)*wet.xyz);
    float path = kind == 21u ? 0.017 : 0.007;
    vec3 shift = lens_shift(s.n,moist,normalize(at),mark.b,path)*mat3(model);
    lens_at += shift;
    pattern = lens_uv(local,n,skin,shift);
    // Very oblique faces send light back into the water.
    float slope = dot(s.n,moist);
    lens_light = mix(0.42,1.0,smoothstep(0.58,1.0,slope));
    s.n = moist;
    lens_water = wet.w;
    s.rough = mix(s.rough,0.078,wet.w);
  }
  #endif


#ifdef LEAF
  if (kind == 1u) {
    vec4 leaf = texture(materials,vec3(skin,17.0));
    float level = branch_level();
    #if !defined(SHADOW) && !defined(MIRROR)
    vec3 width = twig_axis();
    vec4 detail = texture(materials,vec3(skin,19.0));
    #endif
    if (leaf.a < bough_cut(level,true)) discard;
    vec3 canopy = leaf.rgb / leaf.a;
    vec3 tint = mix(vec3(0.69,0.90,0.79),vec3(0.98,1.04,0.71),colour.a);
    float shade = (0.82+0.29*extra) * (0.71+0.38*smoothstep(0.0,0.9,skin.y));
    s.tint = canopy*canopy * tint * vec3(0.61,0.65,0.83) * shade;
    // In a filtered spray the dense interior is darker. Let the thin
    // exposed needles catch warmer light at the margins.
    vec3 reach = vec3(s.n.z,0.001,-s.n.x);
    vec2 tilt = vec2(skin.x-0.5, 0.64 - leaf.a);
    s.n = bend(s.n,reach,tilt * vec2(0.53,0.74));
    s.tint *= mix(vec3(1.34,1.30,1.12),vec3(0.73,0.76,0.81),smoothstep(0.24,0.92,leaf.a));
    s.rough = 0.81;
    s.stuff = 2.0;
    s.open = colour.r;
    #if !defined(SHADOW) && !defined(MIRROR)
    veins(s,detail,width,level);
    #endif
  } else if (kind == 2u) {
    vec4 leaf = texture(materials,vec3(skin,16.0));
    float level = branch_level();
    #if !defined(SHADOW) && !defined(MIRROR)
    vec3 width = twig_axis();
    vec4 detail = texture(materials,vec3(skin,18.0));
    #endif
    if (leaf.a < bough_cut(level,false)) discard;
    vec3 canopy = leaf.rgb / leaf.a;
    s.tint = canopy*canopy*mix(vec3(0.73,0.77,0.69),vec3(1.12,0.84,0.49),extra);
    #if defined(MIRROR)
    s.tint = fall_colour(s.tint,colour.a);
    #elif !defined(CAPTURE) && !defined(SHADOW)
    // Each fork turns at a slightly different time. Settle back
    // into the same tint used by the distant tree.
    float season = colour.a + (extra-0.5)*0.18*(1.0-crown);
    s.tint = fall_colour(s.tint,season);
    #endif
    s.open = colour.r;
    s.stuff = 2.0;
    s.rough = 0.76;
    #if !defined(SHADOW) && !defined(MIRROR)
    veins(s,detail,width,level);
    #endif
  } else if (kind == 3u) {
    // Smooth banded bark. The green-grey lower stem is in deeper shade.
    vec2 st = vec2(skin.x, w.y*0.625);
    vec3 bands = material(st,15.0);
    float lighter = smoothstep(0.005,0.24,local.y);
    s.tint = (0.023 + 0.42*bands.b*bands.b) * mix(vec3(0.51,0.61,0.44), vec3(1.0,0.87,0.71),lighter);
    s.n = bend(s.n, vec3(s.n.z,0.001,-s.n.x), bands.xy-0.5);
    s.rough = 0.59;
    s.open = (0.42+0.46*lighter) * (0.57+0.57*bands.b);
  } else if (kind == 6u) {
    s.tint = vec3(0.24,0.12,0.051)*(0.55+extra*0.61);
    s.rough = 0.84;
    s.open = 0.72;
  } else {
    #ifndef CUT_ONLY
    // Offset the grain from tree to tree. Wrap the same strips down
    // each fluted root, then collect damp lichen on the upper surface.
    float seed = colour.a;
    vec2 bark = vec2(skin.x, w.y * 0.49);
    if (kind == 4u) bark.y -= length(local.xz)*9.4;
    if (kind == 5u) bark = skin+vec2(extra, w.y*0.81);
    bark += vec2(seed,fract(7.5*seed));
    vec3 relief = material(bark,5.0);
    vec3 wood = albedo(bark,4.0);
    s.tint = wood * mix(vec3(0.53,0.57,0.49), vec3(0.91,0.90,0.78), seed);
    s.open = relief.b * (0.54 + 0.32 * smoothstep(0.0, 0.15, local.y));
    s.rough = 0.54 - 0.09*weather.x;
    float high = local.y;
    if (kind == 4u || (kind == 0u && high < 0.20)) {
      vec2 uv = (w.xz + w.y*vec2(0.36,-0.83))*1.12;
      vec3 moss = albedo(uv,6.0);
      vec3 bank = material(uv,7.0);
      float stain = 0.70*bank.b + 0.49*relief.b + 0.35*s.n.y
                   + 0.23*seed - 7.8*max(0.0,high-0.017);
      float lichen = smoothstep(0.60,1.195,stain);
      s.tint = mix(s.tint, moss*vec3(0.41,0.73,0.28),lichen);
      s.open = mix(s.open,0.71*bank.b,lichen);
      s.rough = mix(s.rough,0.72,lichen);
      relief.xy = mix(relief.xy,bank.xy,lichen);
    }
    s.n = bend(s.n, vec3(s.n.z, 0.001, -s.n.x), relief.xy - 0.5);
    #endif
  }
#elif defined(FAR)
  vec2 flip = vec2(colour.a > 0.5 ? 1.0 - skin.x : skin.x, skin.y);
  // The left half contains two different firs per row. The wider
  // wild cherry fills the right half of each row.
  bool cherry = made.w >= 6u;
  float row = float(cherry ? made.w - 6u : made.w / 2u);
  flip.y = (row + flip.y) / 3.0;
  flip.x = cherry ? 0.5 + 0.5 * flip.x : (float(made.w & 1u) + flip.x) * 0.25;
  vec4 seen = texture(tree_tint, flip);
  float lod = max(0.0, log2(length(fwidth(flip)*vec2(textureSize(tree_tint,0))) * 0.53));
  if (seen.a * (1.0 + lod * 0.19) < 0.43) discard;
  #ifndef CUT_ONLY
  vec4 way = texture(tree_face, flip) / max(seen.a, 0.2);
  vec3 bent = way.xyz * 2.0 - 1.0;
  if (colour.a > 0.5) bent.x = -bent.x;
  vec3 forth = s.n;
  vec3 right = vec3(forth.z, 0.0, -forth.x);
  s.n = normalize(right * bent.x + vec3(0.0, bent.y, 0.0) + forth * bent.z);
  vec3 leaf = seen.rgb / max(seen.a, 0.2);
  s.tint = leaf * leaf;
  if (cherry && way.a >= 0.5) s.tint = fall_colour(s.tint,colour.a);
  else if (!cherry) s.tint *= mix(vec3(1.0), vec3(1.28,1.12,1.04), colour.a);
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
  #ifdef BONNET
  // Keep the actual front arms, blades and joints in the cockpit.
  if (local.z < windscreen.y - 0.006 && (kind != 25u || made.w == 128u)) discard;
  #endif
  #ifndef CUT_ONLY
  float far = length(at);
  if (kind == 5u) {
    float ribs = 0.84 + 0.16 * sin(local.x * 524.0);
    s.glow = colour.rgb * extra * 40.0 * ribs;
    s.stuff = 4.0;
  }
  #ifdef CAR
  else if (kind == 3u) bodywork(s, local, normalize(face_local), extra > 0.5);
  else if (kind == 39u) {
    // Moulded plastic and metal both carry beads at the edge of
    // the painted panel. The pull has a fine stipple. Keep its
    // texture in body space so it stays still under passing lamps.
    s.open = extra;
    #ifndef OUTSIDE
    if (dot(at,at) < 20.25 && extra > 0.60) {
      vec3 n = normalize(face_local);
      vec4 drops = panel_water(local,n,badge.w,sweep.w,0.64*px);
      float fade = 1.0-smoothstep(2.2,4.5,length(at));
      drops *= fade;
      if (skin.y < -0.5) {
        vec2 st = local.zy+local.x*vec2(0.82,0.54);
        vec4 stipple = texture(grain,st*4.8);
        vec3 tool = texture(clouds,st*6.2).rgb;
        float fine = 1.0-smoothstep(0.0007,0.0025,px);
        // Fingers polish the underside of the lip with use.
        float worn = smoothstep(0.0,0.73,-n.y);
        vec3 bump = vec3(tool.g-0.5,stipple.rg-0.5);
        bump -= n*dot(bump,n);
        s.n = normalize(s.n+mat3(model)*bump*fine*mix(0.29,0.09,worn));
        s.rough += 0.14*(stipple.b-0.48)+0.13*(tool.b-0.5)-0.098*worn;
        s.tint *= mix(1.0,0.70+0.53*stipple.a+0.20*tool.r,fine);
      }
      s.n = normalize(s.n + mat3(model)*drops.xyz);
      s.rough = mix(s.rough,0.079,drops.w);
    }
    #endif
  }
  else if (kind == 20u) {
    // Moulded ribs across the foot. The exposed lip and the wheel
    // side pick up more dirt than the sheltered back of the strip.
    vec2 st = local.xy + local.z * vec2(0.079,0.034);
    vec3 grainy = texture(grain, st * 3.9).bga;
    float edge = (0.090-local.y) * 112.0;
    float freq = max(fwidth(edge),0.05);
    float ridge = (1.0-smoothstep(0.19,0.89,freq)) * smoothstep(0.0,0.5,edge);
    float groove = ridge * (0.5 + 0.5*cos(6.283185*edge));
    float load = local.x > 0.0 ? condition.y : condition.z;
    float cover = load * (0.51 + 0.57 * smoothstep(0.0,0.17,0.21-local.y) + 0.32*step(0.0,skin.y));
    float muck = smoothstep(0.71,0.88,0.66*grainy.z+cover+0.07*groove);
    s.tint *= 0.84 + 0.33*grainy.y - 0.21*groove;
    s.tint = mix(s.tint, vec3(0.107,0.057,0.025)*(0.42+grainy.x),muck);
    s.rough = 0.43 + 0.17*grainy.x + 0.18*muck;
    s.open *= 0.66+0.34*smoothstep(0.0,0.094,0.22-local.y);
    s.n = normalize(s.n + mat3(model)[1] * (0.15*ridge*sin(6.283185*edge) + (grainy.x-0.5)*0.12));
  }
  else if (kind == 21u) {
    bool circular = extra > 0.5;
    bool amber = extra > 0.15 && extra < 0.45;
    // Half-widths and heights match the shaped and round units
    // on the car, including the small fog lamps on the 205.
    float unit = badge.w == 23.0 ? 0.067
               : badge.w == 9.0 ? 0.089 : badge.w == 6.0 ? 0.092 : 0.086;
    float radius = circular ? unit : amber ? 0.069 : badge.w == 21.0 ? 0.131 : 0.097;
    float height = circular ? 1.0 : (amber ? 0.041 : badge.w == 21.0 ? 0.074 : 0.065)/radius;
    vec3 viewer = -incidence()*mat3(model);
    vec3 face = normalize(face_local);
    float power = badge.w == 86.0 ? pod_axis.z : 1.0;
    if (power > 0.003) {
      s.glow = headlight(pattern*2.0-1.0,viewer,face,radius,height,circular,amber,badge.w == 6.0) * power;
      s.stuff = 4.0;
    } else {
      s.tint = vec3(0.072,0.081,0.091);
      s.rough = 0.077;
      s.stuff = 0.63;
    }
  }
  else if (kind == 30u) {
    // Facets under a rolled edge. The amber reflector is passive and
    // catches other cars' headlights. Only the sidelight has a filament.
    vec2 q = 2.0 * pattern - 1.0;
    float rim = 1.0 - smoothstep(0.72,1.0,max(abs(q.x),abs(q.y)));
    vec2 p = vec2(mix(lens_at.x,lens_at.z,abs(face_local.x)),lens_at.y) * vec2(117,134);
    vec2 waves = cos(6.2832 * p) * (1.0 - smoothstep(vec2(0.15),vec2(0.62),fwidth(p)));
    float facets = (0.63 + 0.21 * waves.x) * (1.0 + 0.26 * waves.y);
    float centre = exp(-2.7 * dot(q,q));
    float lens = (0.49 + 0.51 * rim) * (facets + 0.35 * centre);
    if (badge.w == 6.0 && lens_at.z > 1.5) {
      vec3 viewer = -incidence()*mat3(model);
      s.tint *= saloon_indicator(q,viewer,sign(lens_at.x));
      s.rough = 0.155-0.047*rim;
      s.stuff = 0.32;
    } else if (extra > 0.5) {
      s.glow = colour.rgb * lens * (1.14 + 2.22 * centre);
      s.stuff = 4.0;
    } else {
      s.tint *= lens;
      s.rough = 0.20 - 0.11 * rim;
      s.stuff = 0.32;
    }
  }
  else if (kind == 11u) {
    vec2 q = 2.0*pattern-1.0;
    bool stacked = badge.w == 6.0;
    bool red = extra > 0.7;
    bool white = extra < 0.05;
    bool pair = red && (badge.w == 86.0 || badge.w == 23.0 || badge.w == 9.0);
    float boost = stacked && extra > 0.9 ? 0.0 : min(1.0,coat.w);
    vec3 viewer = -incidence()*mat3(model);
    RearLens rear = tail_lens(q,viewer,normalize(face_local),lens_at,pair,extra,boost,badge.w);
    if (red) {
      // The brake and running filaments share a cup on the long
      // units. The 601 has separate bulbs, one above the other.
      float running = extra > 0.9 ? 0.146+0.38*rear.pool+0.62*rear.mirror+0.67*rear.wire : 0.039;
      float lamp = running+boost*(0.43+0.93*rear.pool+2.55*rear.mirror+4.22*rear.wire);
      lamp *= rear.cover;
      if (badge.w == 86.0) {
        // The lower half of the two-cell unit sits behind smoked
        // acrylic. The reverse insert has its own unfiltered lens.
        float open_part = smoothstep(0.719,0.724,lens_at.y);
        lamp *= 0.33+0.67*open_part;
      }
      if (badge.w == 23.0) {
        float seam = max(line(abs(lens_at.x),0.532,0.0018), line(lens_at.y,0.604,0.0014));
        lamp *= 1.0-0.71*seam*(1.0-smoothstep(3.0,12.0,length(at)));
      }
      lamp *= mix(1.0,0.65,abs(face_local.x));
      s.glow = vec3(lamp,0.003+lamp*0.003,0.008+lamp*0.005);
      s.stuff = 4.0;
    } else {
      float silver = 0.26+0.23*rear.pool+0.50*rear.mirror+0.11*rear.wire;
      s.tint *= silver*rear.cover;
      s.rough = 0.17;
      s.stuff = 0.22;
      if (white && reverse_flux > 0.0001) {
        float lamp = (1.07+3.26*rear.pool+4.6*rear.mirror+8.94*rear.wire)*rear.cover;
        s.glow = s.tint*from_above(s.n) + reverse_colour(reverse_flux)*(reverse_flux*lamp);
        s.stuff = 4.0;
      }
    }
  }
  else if (kind == 12u) registration(s);
  else if (kind == 13u) {
    int row = int(extra*10.0+0.5);
    if (row == 2) {
      s.tint = mix(colour.rgb,vec3(0.008),hub_print(skin));
    } else if (row == 3 && badge.w == 86.0) {
      // The small red name shows through the right-hand smoked cover.
      vec2 p = vec2(-local.x-0.471,local.y-0.795) / vec2(0.208,0.019);
      if (all(lessThan(abs(p),vec2(0.51,0.71)))) {
        float ink = hatch_print(p+0.5,4);
        s.tint = mix(colour.rgb,vec3(0.37,0.023,0.030),ink);
      }
    } else if (row == 1 && badge.w == 86.0) {
      float ink = hatch_print((skin-0.5)*vec2(1.06,1.52)+0.5,3);
      s.tint = mix(vec3(0.010),colour.rgb,ink);
      s.stuff = 0.25;
    } else if (badge.w == 21.0) {
      float ink = quarter_print(skin,row == 9,local.x < 0.0);
      s.tint = mix(vec3(0.010,0.011,0.014),colour.rgb,ink);
      s.rough = mix(0.43,0.29,ink);
    } else {
      int mark = badge.w == 9.0 && local.z < -1.8 ? 14 : row;
      float label = wordmark(skin,mark);
      s.tint = mix(vec3(0.008),vec3(0.74),label);
      s.stuff = 0.3;
    }
  }
  else if (kind == 8u) {
    if (extra > 0.5) tyre(s);
    else {
      s.tint = vec3(0.020);
      s.rough = 0.52;
    }
  }
  else if (kind == 9u) {
    // A stamped mesh in front of the radiator, behind the grille
    // slats. Integrate the openings as the wires become subpixel.
    vec2 cell = mat2(0.707,0.707,-0.707,0.707) * (local.xy * vec2(68,95));
    vec2 spread = max(fwidth(cell),0.012);
    vec2 dist = abs(fract(cell)-0.5);
    vec2 coverage = smoothstep(vec2(0.38)-0.5*spread,vec2(0.38)+0.5*spread,dist);
    coverage = mix(coverage,vec2(0.24),smoothstep(vec2(0.48),vec2(1.0),spread));
    float wire = 1.0 - (1.0 - coverage.x) * (1.0 - coverage.y);
    s.tint = vec3(0.005) + vec3(0.037) * wire;
    s.open = 0.52 + 0.48 * wire;
    s.rough = 0.52 - 0.19 * wire;
    s.stuff = 0.24;
  }
  else if (kind == 54u || kind == 55u) {
    // At this distance several strokes of a dial can share a pixel.
    // Integrate the luminous surface before it goes through the lens.
    vec2 uv = vec2((skin.x + float(kind - 54u))*0.5,skin.y);
    vec2 dx = dFdx(uv)*0.28, dy = dFdy(uv)*0.28;
    vec3 lcd = texture(instruments,uv+dx+dy).rgb + texture(instruments,uv+dx-dy).rgb
             + texture(instruments,uv-dx+dy).rgb + texture(instruments,uv-dx-dy).rgb;
    float rim = min(min(skin.x,1.0-skin.x)*2.0,min(skin.y,1.0-skin.y));
    float glow = (kind==54u ? 3.2 : 2.8)*smoothstep(0.0,0.04,rim);
    s.glow = lcd*lcd*(glow/16.0)+vec3(0.003,0.009,0.014);
    s.stuff = 4.0;
  }
  else if (kind == 56u) {
    vec3 lamp = shift_light(extra,tach.x,tach.y);
    s.glow = lamp*lamp*6.8;
    s.stuff = 4.0;
  }
  else if (kind >= 50u) s.open = 0.74;
  else if (kind == 49u) s.open = 0.82;
  else if (kind == 38u) s.open = 0.75;
  else if ((kind >= 40u && kind <= 42u) || kind == 44u || kind == 45u || kind == 46u) {
    vec2 st = local.xy + local.z * vec2(0.43,0.89);
    float grit = texture(grain,st/148.0).r - 0.5;
    // The upper sleeve continues the forearm's weave and side panel.
    vec2 uv = kind == 46u ? vec2(skin.x,1.0+skin.y*(317.0/244.0)) : skin;
    float relief = tailoring(kind == 46u ? 9u : kind-32u,made.w,uv,grit,s.tint);
    s.n = nap(at*1000.0,s.n,relief);
    s.open = 0.83;
  }
  else if (kind == 17u && made.w == 232u) {
    // Cloth held at the edges and stretched over shallow bows. The
    // old vinyl liner has rows of staggered ventilation pinholes.
    vec2 st = local.xz;
    float rib = abs(fract(skin.y*2.0)-0.5);
    float seam = line(rib,0.0,0.006);
    float edge = 1.0-max(abs(skin.x),abs(skin.y));
    float nap = textile(st*5.2,vec2(0,0));
    vec2 pitch = st / 0.0048;
    float sharp = 1.0-smoothstep(0.28,0.85,length(fwidth(pitch)));
    pitch.x += 0.5*mod(floor(pitch.y),2.0);
    float hole = (1.0-smoothstep(0.065,0.19,length(fract(pitch)-0.5)))*sharp;
    float press = line(edge,0.066,0.007);
    s.tint *= 0.79+0.28*nap-0.43*seam+0.11*line(rib,0.017,0.008);
    s.tint *= 1.0-0.34*press-(badge.w==6.0 ? 0.67*hole : 0.0);
    s.open = mix(0.24,0.63,smoothstep(0.015,0.18,edge));
  }
  else if (kind == 17u || kind == 23u || (kind >= 31u && kind != 34u && kind != 39u)) {
    vec2 st = local.xy + local.z * vec2(0.65,0.81);
    if (kind >= 40u) st = skin * vec2(0.25,0.22);
    vec2 weave = sin(st * 2130.0);
    vec2 pitch = fwidth(st) * 2130.0;
    s.tint *= 0.93 + 0.11 * weave.x * weave.y * (1.0-smoothstep(0.7,3.8,max(pitch.x,pitch.y)));
    float seam = abs(skin.x-0.5);
    vec3 ivory = vec3(0.69,0.61,0.49);
    vec3 red = vec3(0.53,0.046,0.016);
    if (kind == 17u && made.w == 224u) {
      s.tint = door_card(s.tint,local,badge.w == 6.0 || badge.w == 18.0,badge.w == 9.0);
    } else if (kind == 17u && made.w == 237u) {
      // The centre pad has a sewn perimeter and an embroidered crest.
      float edge = inside(skin,vec2(0.5),vec2(0.423,0.40),0.112);
      float inner = inside(skin,vec2(0.5),vec2(0.414,0.39),0.109);
      vec2 mark = (skin-vec2(0.5,0.615))*vec2(1.81,4.13)+0.5;
      float ink = wordmark(mark,13)*step(abs(mark.x-0.5),0.5)*step(abs(mark.y-0.5),0.5);
      s.tint = mix(s.tint,red*0.64,edge-inner);
      s.tint = mix(s.tint,ivory*0.83,ink);
    } else if (kind == 31u) {
      // Piped shoulder yoke and narrow seams in the quilted suit.
      float x = abs(local.x);
      float yoke = skin.y-0.912+0.013*cos(15.8*x);
      float field = smoothstep(0.0,0.008,yoke);
      s.tint = mix(s.tint,red*0.82,field);
      s.tint = mix(s.tint,ivory,line(yoke,-0.008,0.002));
      float stitch = abs(fract(skin.y*13.0)-0.5);
      s.tint *= 1.0-0.31*line(stitch,0.0,0.014);
      s.tint *= 0.53+0.47*smoothstep(0.003,0.021,x);
      s.open = 0.85-0.36*field;
    } else if (kind == 32u) {
      // Woven webbing with a rolled edge. The stitched size label sits
      // below the metal slider. Fade the threads before they alias.
      float grain = cos(skin.x*109.956)*cos(skin.y*1600.0);
      float thread = (1.0-smoothstep(0.18,1.8,fwidth(skin.x)*109.956));
      s.tint *= (0.93 + 0.07*grain*thread)*(1.0-0.43*line(seam,0.444,0.019));
      s.tint = mix(s.tint,red*0.23,smoothstep(0.457,0.499,seam));
      vec2 label = vec2((skin.y-0.765)*10.0,0.5-skin.x)*vec2(sign(local.x),sign(local.x))+0.5;
      float cloth = inside(label,vec2(0.5),vec2(0.49,0.392),0.053);
      vec2 printAt = (label-0.5)*vec2(1.13,1.53)+0.5;
      float ink = wordmark(printAt,13)*step(abs(printAt.x-0.5),0.5)*step(abs(printAt.y-0.5),0.5);
      float seamLine = line(abs(label.y-0.5),0.337,0.01);
      vec3 printColour = mix(vec3(0.015,0.019,0.027),ivory,max(ink,seamLine*0.52));
      s.tint = mix(s.tint,printColour,cloth);
      s.open = 0.94-0.32*line(skin.y,0.857,0.024);
    } else if (kind >= 35u && kind <= 37u) {
      s.tint = leg_trim(s.tint,skin,kind);
    }
    if (kind != 31u && kind != 32u) s.open = kind >= 40u ? 0.83 : extra;
  }
  else if (kind == 18u) {
    // The paint runs across the curved crown and returns below the
    // hinges. Match the pair of numbers to the field, including replays.
    float turn = abs(skin.x-0.5);
    float h = skin.y;
    float wave = cos(12.56637*turn);
    vec3 ivory = vec3(0.82,0.78,0.66);
    vec3 navy = vec3(0.009,0.024,0.048);
    vec3 accent = vec3(0.57,0.023,0.008);
    if (badge.w == 6.0) accent = vec3(0.024,0.26,0.23);
    if (badge.w == 23.0) accent = vec3(0.056,0.16,0.57);
    if (badge.w == 18.0) accent = vec3(0.73,0.12,0.006);
    if (badge.w == 21.0) navy = vec3(0.014,0.085,0.29);
    if (badge.w == 9.0) ivory *= vec3(0.58,0.54,0.45);
    float crest = h-0.083-0.020*wave+0.006*sin(6.283*turn);
    float jaw = h+0.074+0.019*wave-0.031*smoothstep(0.22,0.46,turn);
    s.tint = mix(ivory,navy,max(line(crest,0.003,0.019),line(jaw,0.0,0.014)));
    s.tint = mix(s.tint,accent,max(line(crest,0.006,0.0105),line(jaw,-0.021,0.0042)));
    s.tint = mix(s.tint,ivory,line(crest,-0.0068,0.0014));
    s.tint = mix(s.tint,navy,max(line(crest,0.028,0.002),line(jaw,0.020,0.0018)));
    float zone = skin.x-0.5;
    vec2 num = vec2((zone-sign(zone)*0.341)*38.0,0.084-h*25.0);
    num.x += num.y*0.13;
    s.tint = mix(s.tint,navy,race_number((num+vec2(1.0,0.5))*vec2(96.0,144.0)));
    float rim = min(abs(h-(0.025+0.042*wave)),0.26-turn);
    s.open = 0.94 - 0.18*(1.0-smoothstep(0.0,0.018,rim))*(1.0-step(0.25,turn));
    s.rough = 0.197;
    s.stuff = 3.0;
    // On the reduced helmet the visor follows the brow on the same
    // shell. The close model carries a separate clear acrylic lens.
    if (made.w == 230u) {
      float edge = min(0.208-turn,min(h+0.043,0.062-h));
      s.tint = mix(s.tint,vec3(0.012,0.024,0.042),smoothstep(-0.006,0.002,edge));
    }
    #ifdef HELMET_LIGHT
    if (driver != 0) helmet_light(s,false);
    #endif
  }
  else if (kind == 19u) {
    float edge = min(min(skin.x,skin.y),min(1.0-skin.x,1.0-skin.y));
    float lens = smoothstep(0.009,0.038,edge);
    float angle = clamp(dot(s.n,normalize(-at)),0.0,1.0);
    float tint = smoothstep(0.02,0.95,angle);
    vec3 smoke = mix(vec3(0.18,0.064,0.018),vec3(0.026,0.074,0.12),tint);
    smoke = mix(smoke,vec3(0.018,0.029,0.041),smoothstep(0.52,0.93,skin.y));
    float sunstrip = smoothstep(0.806,0.812,skin.y);
    s.tint = mix(vec3(0.006),smoke,lens);
    s.tint = mix(s.tint,vec3(0.011,0.019,0.029),sunstrip);
    s.tint = mix(s.tint,vec3(0.71,0.030,0.016),line(skin.y,0.825,0.010));
    vec2 label = (skin-vec2(0.5,0.910))*vec2(7.0,7.56)+0.5;
    float ink = wordmark(label,13)*step(abs(label.x-0.5),0.5)*step(abs(label.y-0.5),0.5);
    s.tint = mix(s.tint,vec3(0.75,0.77,0.68),ink);
    s.open = 0.76;
    s.rough = mix(0.32,0.056,lens*(1.0-sunstrip));
    s.stuff = mix(0.93,0.17,sunstrip)*lens;
    #if defined(CAR) && !defined(BONNET)
    float pixel = max(0.13,0.38*length(fwidth(local))*1000.0);
    float show = lens*(1.0-sunstrip)*smoothstep(0.015,0.085,angle)
               * (1.0-smoothstep(2.4,6.0,length(at)));
    if (show>0.001) {
      float seat = driver == 0 ? 0.0 : badge.w == 86.0 ? -1.0 : 1.0;
      vec3 under = eyes(local,face_local,badge.w,pixel,seat);
      // The near shield is resolved in the light pass, including
      // the return from the second surface and its absorption.
      #ifdef HELMET_LIGHT
      if (driver != 0 && lens*(1.0-sunstrip) > 0.5) {
        s.tint = mix(s.tint,under,show);
        helmet_light(s,true);
      } else
      #endif
      {
        vec3 smoke_tint = mix(vec3(0.17,0.10,0.075),vec3(0.78,0.84,0.94),tint);
        s.tint = mix(s.tint,under*smoke_tint,show);
        s.stuff = mix(s.stuff,0.0,show);
      }
    }
    #endif
  }
  #else
  else if (kind == 1u) ground(s, w, far);
  else if (kind == 2u) gravel(s, w, skin.x, skin.y, sqrt(colour.r) * 12.0 - 6.0, far);
  else if (kind == 6u) { s.tint = texture(signs, skin).rgb; s.tint *= s.tint; }
  else if (kind == 41u) delineator(s,w);
  else if (kind == 42u) catseye(s);
  else if (kind == 40u) {
    // Retroreflective sheeting shares the ordinary colour and normal
    // buffers. Its return is evaluated only in the headlight pass.
    s.stuff = 6.0 + extra;
  }
  else if (kind == 7u) {
    vec2 a = texture(clouds, w.xz * 0.06 + eye.w * vec2(0.010, 0.006)).rg - texture(clouds, w.xz * 0.06 + eye.w * vec2(0.010, 0.006) + 0.013).rg;
    vec2 b = texture(clouds, w.zx * 0.017 - eye.w * vec2(0.004, 0.003)).ba - texture(clouds, w.zx * 0.017 - eye.w * vec2(0.004, 0.003) + 0.013).ba;
    float calm = 1.0 / (1.0 + far * 0.012);
    s.n = normalize(vec3((a.x + b.x) * 0.55 * calm, 1.0, (a.y + b.y) * 0.55 * calm));
    // Opposing capillary waves break up the reflection of the far bank.
    vec2 wave = vec2(sin(dot(w.xz,vec2(0.8,2.1)) + eye.w * 1.4),
                     cos(dot(w.xz,vec2(-1.6,0.5)) - eye.w));
    s.n = normalize(s.n + vec3(wave.x,0.0,wave.y) * 0.034);
    float bed = texture(chart, terrain_uv(w.xz)).r;
    float shallow = 1.0 - smoothstep(0.0, 3.8, w.y - bed);
    s.tint = mix(vec3(0.009,0.047,0.058), vec3(0.045,0.155,0.142), shallow);
    s.rough = 0.08 + 0.09 * shallow;
    s.stuff = 5.0;
  }
  else if (kind == 28u) {
    vec2 wet = texture(grain, w.xz*0.84+vec2(w.y*1.83,-w.y*2.7)).gb;
    s.rough = 0.27 + 0.32*wet.y;
    s.tint *= 0.79+0.38*wet.x;
    s.open = 0.81 + 0.16*extra;
  }
  else if (kind == 27u) {
    // Red and white diagonals blur towards their average in the distance.
    float band = skin.x*10.0 - 0.15*skin.y;
    float blur = max(0.006,0.5*fwidth(band));
    float red = smoothstep(0.25-blur,0.25+blur,abs(fract(band)-0.5));
    s.tint = mix(s.tint,vec3(0.80,0.025,0.013),red);
    s.open = 0.91;
  }
  else if (kind == 29u) {
    // The W-beam is a thin sheet. Its folded faces point into the
    // road, so a camera up on the bank must shade the opposite side.
    if (!gl_FrontFacing) s.n = -s.n;
    s.open = 0.62;
    #ifndef MIRROR
    // One repeat runs post to post. Rain leaves dark runs below
    // the fasteners and wears the exposed silver ridges smooth.
    vec3 grainy = texture(grain, skin * vec2(3.55,0.82)).bga;
    vec3 zinc = texture(clouds, skin * vec2(2.07,0.64)).rgb;
    float seam = (fract(skin.x+0.5)-0.5)*4.0;
    float lip = min(abs(skin.y-0.72),abs(skin.y-0.51));
    float worn = (1.0-smoothstep(0.0,0.065,lip))*smoothstep(0.27,0.72,zinc.g);
    float drip = (1.0-smoothstep(0.0,0.035,abs(seam)+0.014*grainy.b))
      *smoothstep(0.0,0.09,0.617-skin.y);
    float edge = smoothstep(0.733,0.780,skin.y);
    s.tint *= (0.53 + 0.57 * zinc.r + 0.46*grainy.g + 0.31*edge) * (1.0-0.43*drip);
    s.rough = 0.48 - 0.23*worn + 0.16*(zinc.b-0.55) - 0.13*edge;
    vec2 bolt = vec2(seam,skin.y-0.620);
    float d = length(bolt);
    float px = max(0.001,length(fwidth(skin*vec2(4,1)))*0.46);
    float close = 1.0-smoothstep(0.008,0.024,px);
    float rim = (1.0-smoothstep(0.024-px,0.024+px,d))*close;
    float cap = (1.0-smoothstep(0.016-px,0.016+px,d))*close;
    vec3 tangent = normalize(vec3(s.n.z,0,-s.n.x));
    s.tint = mix(s.tint,vec3(0.026),rim);
    s.tint = mix(s.tint,vec3(0.42,0.39,0.35),cap);
    s.n = normalize(s.n + (bolt.x*tangent+vec3(0,bolt.y,0))*cap*46.0);
    s.n = normalize(s.n + (grainy.xyy-0.5)*0.042);
    s.open = mix(s.open,0.91,edge);
    #endif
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
  #endif
  // Only unassigned materials store ambient occlusion in the last
  // byte. The paint, wheels and driver use it to identify parts.
  else if (extra > 0.0) s.open = extra;
  #ifdef CAR
  #ifdef OUTSIDE
  bool lens = kind == 11u || kind == 30u || kind == 21u;
  #endif
  if (lens || kind == 12u || kind == 39u || (kind == 3u && local.y < 1.13)) {
    deposits(s, local, abs(normalize(face_local).x), lens, kind == 3u && extra > 0.5);
  }
  #ifndef OUTSIDE
  if (lens) s.glow *= lens_light;
  if (shell && mark_count > 0) {
    float mud = mark.r;
    float wet = mark.a;
    vec3 clay = mix(vec3(0.018,0.010,0.006),vec3(0.210,0.116,0.054),mark.g/max(0.001,mud));
    s.tint = mix(s.tint,clay,mud)*(1.0-0.14*wet);
    s.rough = mix(mix(s.rough,0.57-0.15*grit,mud),0.072,wet);
    if (!lens) s.n = nap(at*1000.0,s.n,min(4.0,mark.b));
    else lens_water = mix(lens_water,1.0,clamp(wet,0.0,1.0));
    s.glow = s.glow*(1.0-0.99*mud) + 0.14*clay*mud;
    if (s.stuff >= 3.0 && s.stuff < 3.5) {
      // Union of the water already on the panel and this splash.
      s.stuff = mix(s.stuff,3.375,clamp(wet,0.0,1.0));
    }
    if (mud > 0.94 && s.stuff < 8.0) s.stuff = 0.0;
  }
  // Light through a transparent cover. Keep the water film separate
  // from the peak intensity, which takes the usual roughness channel.
  if (lens && s.stuff == 4.0) s.stuff = 4.125+0.25*lens_water;
  #endif
  #endif
  #endif
#endif

// Complementary coverage through the overlap keeps both detail
// levels from drawing a hard edge on a moving frame.
#if (!defined(OUTSIDE) && (defined(LEAF) || defined(FAR))) || (defined(SHADOW) && defined(LEAF))
  #ifdef SHADOW
  float choice = hash12(gl_FragCoord.xy);
  #else
  float choice = hash12(gl_FragCoord.xy + mod(sun.w, 61.0) * 7.0);
  #endif
  #ifdef LEAF
  if (choice < crown) discard;
  #else
  if (choice >= crown) discard;
  #endif
#endif
#ifdef SHADOW
  return;
#elif defined(CAPTURE)
  out_tint = vec4(sqrt(s.tint), 1.0);
  out_face = vec4(s.n * 0.5 + 0.5, 0.495 * s.open + (kind == 1u || kind == 2u ? 0.5 : 0.0));
  out_drift = vec2(0.0);
#else
  #ifdef MIRROR
  if (s.stuff >= 8.0) s.glow = s.tint * plate_light(s.stuff);
  // The secondary cameras share the sun maps and sky of the main
  // view. Approximate the diffuse part only, with one shadow lookup.
  vec2 key = terrain_uv(w.xz);
  bool foliage = s.stuff > 1.5 && s.stuff < 2.5;
  float nl = dot(s.n, sun.xyz);
  float far_off = length(at);
  vec3 ray = at/max(0.001,far_off);
  float lit = smoothstep(-5.0, 0.4, w.y - textureLod(chart,key,0.0).g);
  if (lit>0.01 && (nl>0.0 || foliage)) {
    lit *= sunlight(shadows,at + (foliage ? sun.xyz : s.n)*min(0.095,0.0026*far_off),far_off);
  }
  float d = max(nl,0.0)/PI;
  if (foliage) {
    float wrap = clamp((nl+0.45)/1.45,0.0,1.0);
    float forward = 1.5*pow(clamp(dot(ray,sun.xyz),0.0,1.0),3.0)+0.22;
    d = wrap*(2.6/PI) + 0.62*forward*s.open;
  }
  vec3 c = s.tint * (direct_at(w)*d*lit + 0.92*from_above(s.n)*s.open) + s.glow;
  #if !defined(FAR) && !defined(CAR)
  // Contact patches and dipped light on the gravel are visible in
  // both mirrors. The tiny reflected road uses one lobe per lamp pair.
  if (kind == 2u) {
    for (int i = 0; i < 6; ++i) {
      vec3 delta = w - cars[i].xyz;
      if (dot(delta,delta) > 400.0) continue;
      vec3 axis = heading[i].xyz;
      vec3 left = cross(upright[i].xyz,axis);
      float side = dot(delta,left);
      float along = dot(delta,axis);
      vec2 local = beam_space(i,side,along);
      float z = local.y;
      c *= floor_light(side,along,dot(delta,upright[i].xyz),upright[i].w,heading[i].w);
      if (z > 0.0) {
        float spread = (abs(local.x) - lamps[i].x) / (0.50 + z*0.34);
        float beam = exp(-spread*spread) * smoothstep(0.0,1.8,z) * (1.0-smoothstep(12.0,19.5,z));
        if (i == 0) beam *= pod_axis.z;
        c += vec3(1.0,0.71,0.39) * (2.7 * s.tint + 0.12) * beam * (42.0 / (28.0+z*z));
      } else if (i == 0) {
        vec2 to = vec2(abs(side)-lamps[0].z,along+tail_reach(0));
        c += vec3(1.0,0.016,0.004) * (0.044+0.22*cars[0].w) / (0.36+dot(to,to));
      }
    }
  }
  #endif
  float through = haze(ray,far_off);
  c = ridge_light(c,valley_colour(ray,far_off,heaven),through,ray,far_off,heaven,clouds);
  // The linear inverse range of the first surface survives filtering.
  // Reserve zero for the sky, negative values for moving vehicles.
  #ifdef CAR
  const float motion = -1.0;
  #else
  const float motion = 1.0;
  #endif
  light = vec4(min(c, vec3(60.0)), motion / max(far_off,0.1));
  #else
  // Glittering normals make noise, so what the eye cannot resolve becomes roughness.
  vec3 dx = dFdx(s.n), dy = dFdy(s.n);
  float busy = min(0.18, 0.35 * (dot(dx, dx) + dot(dy, dy)));
  s.rough = sqrt(clamp(s.rough * s.rough + (s.stuff > 1.5 && s.stuff < 2.5 ? 0.0 : busy * 0.5), 0.0, 1.0));
  vec3 kept = s.stuff > 3.5 && s.stuff < 4.5 ? s.glow / (1.0 + max(s.glow.r, max(s.glow.g, s.glow.b))) : s.tint;
  if (s.stuff > 3.5 && s.stuff < 4.5) s.rough = max(s.glow.r, max(s.glow.g, s.glow.b));
  out_tint = vec4(sqrt(clamp(kept, 0.0, 1.0)), s.open);
  #ifdef CAR
  // Only the near driver's helmet and coveralls are lit through
  // the local car's windows. Preserve the underlying material.
  if (driver != 0) s.stuff = -2.0-s.stuff;
  #endif
  out_face = vec4(fold(s.n), s.rough, s.stuff);
  out_drift = (now.xy / now.w - before.xy / before.w) * 0.5;
  #if defined(CAR) && !defined(BONNET) && !defined(AXLES)
  // The centre ray of a still has no previous frame, reprojection
  // or motion blur. Borrow the unused velocity for a subject ID and
  // axial depth. All later rays need real motion for reflections.
  if (driver == 3) {
    if (kind == 19u && to_eye != 0.0) {
      out_drift = vec2(to_eye < 0.0 ? 10.0 : 11.0, now.w*(1.0+abs(to_eye)/length(at)));
    } else if (kind == 40u || kind == 42u || kind == 44u || kind == 45u) {
      // The unposed grip identifies the shifting hand even at lock.
      bool inner = (badge.w == 86.0) == (local.x < 0.0);
      out_drift = vec2(inner ? 8.0 : 9.0, now.w);
    }
  }
  #endif
  #endif
#endif
}
