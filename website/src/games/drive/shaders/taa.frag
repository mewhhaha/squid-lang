// Each frame looks through slightly different spots. Joined with the frames
// before it, every pixel is made of many looks.
in vec2 uv;
uniform sampler2D fresh;
uniform sampler2D past;
uniform sampler2D drift;
uniform highp sampler2D depths;
uniform float keep;
layout(location = 0) out vec4 light;

vec3 squash(vec3 c) { return c / (1.0 + max(c.r, max(c.g, c.b))); }
vec3 stretch(vec3 c) { return c / max(1.0 - max(c.r, max(c.g, c.b)), 0.0012); }
vec3 ycc(vec3 c) { return vec3(dot(c, vec3(0.25, 0.5, 0.25)), dot(c, vec3(0.5, 0.0, -0.5)), dot(c, vec3(-0.25, 0.5, -0.25))); }
vec3 rgb(vec3 c) { float t = c.x - c.z; return vec3(t + c.y, c.x + c.z, t - c.y); }

vec4 sharp_past(vec2 u) {
  vec2 p = u * size.xy;
  vec2 m = floor(p - 0.5) + 0.5;
  vec2 f = p - m;
  vec2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
  vec2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
  vec2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
  vec2 w3 = f * f * (-0.5 + 0.5 * f);
  vec2 w12 = w1 + w2;
  vec2 t0 = (m - 1.0) * size.zw, t3 = (m + 2.0) * size.zw, t12 = (m + w2 / w12) * size.zw;
  vec4 centre = textureLod(past, t12, 0.0);
  vec3 c = textureLod(past, vec2(t12.x, t0.y), 0.0).rgb * w12.x * w0.y
    + textureLod(past, vec2(t0.x, t12.y), 0.0).rgb * w0.x * w12.y
    + centre.rgb * w12.x * w12.y
    + textureLod(past, vec2(t3.x, t12.y), 0.0).rgb * w3.x * w12.y
    + textureLod(past, vec2(t12.x, t3.y), 0.0).rgb * w12.x * w3.y;
  float all_w = w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y;
  return vec4(max(c / all_w, vec3(0.0)),centre.a);
}
void main() {
  ivec2 at = ivec2(gl_FragCoord.xy);
  if (keep < 0.0) {
    // At rest every ray samples one point of the same lens. Average
    // linear radiance at this pixel. Reprojection or neighbourhood
    // clipping would bring out-of-focus branches back into focus.
    vec3 now = texelFetch(fresh,at,0).rgb;
    if (keep > -1.0) now = mix(texelFetch(past,at,0).rgb,now,-keep);
    light = vec4(now,1.0-texelFetch(depths,at,0).r);
    return;
  }
  vec3 m1 = vec3(0.0), m2 = vec3(0.0), here = vec3(0.0);
  vec3 west = vec3(0), east = vec3(0), north = vec3(0), south = vec3(0);
  float surfaceDepth = 0.0;
  float nearest = 2.0;
  ivec2 near_at = at;
  for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
    ivec2 q = clamp(at + ivec2(x, y), ivec2(0), ivec2(size.xy) - 1);
    vec3 c = ycc(squash(texelFetch(fresh, q, 0).rgb));
    if (y == 0) {
      if (x < 0) west = c;
      else if (x > 0) east = c;
      else here = c;
    } else if (x == 0) {
      if (y > 0) north = c;
      else south = c;
    }
    m1 += c;
    m2 += c * c;
    float z = texelFetch(depths, q, 0).r;
    if (x==0 && y==0) surfaceDepth = 1.0-z;
    if (z < nearest) { nearest = z; near_at = q; }
  }
  m1 /= 9.0;
  vec3 spread = sqrt(max(m2 / 9.0 - m1 * m1, vec3(0.0)));
  // On cuts or at the edge of a pan, reconstruct coverage from this
  // frame. Sample along a step in the roofline without spreading it
  // into the sky. A single lit bulb keeps its peak radiance.
  vec2 gradient = abs(vec2(east.x-west.x,north.x-south.x));
  float along = (gradient.y+0.002)/(gradient.x+gradient.y+0.004);
  vec3 nearby = mix(north+south,east+west,along)*0.5;
  float edge = smoothstep(0.055,0.44,spread.x/(0.024+m1.x));
  vec3 peak = rgb(here);
  float hot = smoothstep(0.45,0.95,max(peak.x,max(peak.y,peak.z)));
  // At a corner include the diagonals so a straight edge does
  // not suddenly turn into a zigzag at its last pixel.
  vec3 covered = mix(here, mix(nearby,m1,0.28),edge*0.63*(1.0-hot));
  if (keep == 0.0) {
    light = vec4(max(stretch(rgb(covered)),vec3(0.0)),surfaceDepth);
    return;
  }
  vec2 move = texelFetch(drift, near_at, 0).xy;
  if (nearest >= 1.0) {
    vec4 q = unlens * vec4(uv * 2.0 - 1.0, 1.0, 1.0);
    vec4 old = lens_before * vec4(q.xyz / q.w, 1.0);
    vec4 now = lens_still * vec4(q.xyz / q.w, 1.0);
    move = (now.xy / now.w - old.xy / old.w) * 0.5;
  }
  vec2 from = uv - move;
  float k = keep;
  if (any(lessThan(from, vec2(0.0))) || any(greaterThan(from, vec2(1.0)))) k = 0.0;
  vec4 history = sharp_past(from);
  vec3 before = ycc(squash(history.rgb));
  // The spare channel holds reversed window depth. If a car or a
  // wiper has uncovered the road, forget its old colour immediately.
  float closer = max(history.a,surfaceDepth);
  float occlusion = abs(history.a-surfaceDepth)/max(0.0001,closer);
  k *= 1.0-smoothstep(0.55,0.91,occlusion)*smoothstep(0.004,0.032,closer);
  vec3 box = spread * 1.25 + 0.0008;
  vec3 off = (before - m1) / box;
  float most = max(abs(off.x), max(abs(off.y), abs(off.z)));
  if (most > 1.0) before = m1 + (before - m1) / most;
  float fast = length(move * size.xy);
  k *= mix(1.0, 0.90, clamp(fast / 24.0, 0.0, 1.0));
  // The new sample takes over when the old colour falls far
  // outside the visible range. This happens behind a passing car.
  k *= 1.0-0.60*smoothstep(2.5,9.0,most);
  here = mix(covered,here,smoothstep(0.0,0.84,k));
  light = vec4(max(stretch(rgb(mix(here, before, k))), vec3(0.0)), surfaceDepth);
}
