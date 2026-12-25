// From light to a picture, the way film does it.
in vec2 uv;
uniform sampler2D bright;
uniform sampler2D glow_map;
uniform sampler2D metered;
uniform float shade;

layout(location = 0) out vec4 colour;

vec3 film(vec3 c) {
  // Stephen Hill's fit of the ACES curve.
  c = mat3(0.59719, 0.07600, 0.02840, 0.35458, 0.90834, 0.13383, 0.04823, 0.01566, 0.83777) * c;
  c = (c * (c + 0.0245786) - 0.000090537) / (c * (0.983729 * c + 0.4329510) + 0.238081);
  return clamp(mat3(1.60475, -0.10208, -0.00327, -0.53108, 1.10813, -0.07276, -0.07367, -0.00605, 1.07602) * c, 0.0, 1.0);
}
vec3 look(vec2 u) { return textureLod(bright, u, 0.0).rgb; }
void main() {
  float scale = min(out_size.y / 720.0, out_size.x / 1050.0);
  vec2 p = (uv - vec2(0.5, 0.0)) * out_size / scale;
  vec2 pivot = p - vec2(-42.0, 144.0);
  float phase = eye.w * 0.64;
  vec3 bead = vec3(0.0);
  if (driver.x > 0.5) {
    float wet = wiped(pivot, phase);
    bead = drops(p / 36.0, eye.w, wet) + drops(p / 16.0 + 1.7, eye.w * 1.3, wet);
  }
  vec2 glass = uv + bead.xy * 0.64;
  vec2 px = size.zw;
  vec2 mid = uv - 0.5;
  // Glass bends red and blue a little differently towards the edge.
  vec2 fringe = mid * dot(mid, mid) * 0.0035;
  vec3 c = vec3(look(glass - fringe).r, look(glass).g, look(glass + fringe).b);
  vec3 soft = (look(glass + vec2(px.x, 0.0)) + look(glass - vec2(px.x, 0.0)) + look(glass + vec2(0.0, px.y)) + look(glass - vec2(0.0, px.y))) * 0.25;
  vec3 crisp = c + (c - soft) * 0.38;
  c = clamp(crisp, min(c, soft) * 0.6, max(c, soft) * 1.35);
  vec3 halo = textureLod(glow_map, uv, 0.0).rgb;
  c = mix(c, halo, 0.055);
  // The lens opens in the woods and closes against the sun, but not all the way.
  float lens_open = clamp(exp2((-0.55 - texelFetch(metered, ivec2(0), 0).r) * 0.62), 0.5, 3.0);
  c *= mood.w * lens_open * (1.0 - 0.55 * dot(mid, mid) * 1.5);
  // Shadows lean to blue and lights to gold.
  float bright_by = dot(c, vec3(0.2126, 0.7152, 0.0722));
  c *= mix(vec3(0.93, 0.99, 1.10), vec3(1.035, 1.0, 0.95), smoothstep(0.0, 0.5, bright_by));
  c = film(c * 1.35);
  c = mix(vec3(dot(c, vec3(0.2126, 0.7152, 0.0722))), c, 1.07);
  c = pow(max(c, 0.0), vec3(1.0 / 2.2));
  // Falling rain lengthens at speed and catches the low sun.
  vec2 rain = p + vec2(p.y * 0.16, eye.w * 820.0);
  vec2 cell = rain / vec2(9.0, 76.0);
  float streak = edge(abs(fract(cell.x) - 0.5) * 9.0 - 0.35) * step(0.89, hash12(floor(cell)));
  c += streak * (0.055 + driver.w * 0.001) * edge(abs(fract(cell.y) - 0.5) * 76.0 - 10.0);
  if (driver.x > 0.5) {
    c *= 1.0 - 0.39 * bead.z;
    c += vec3(0.97,0.98,1.0) * (max(0.0, bead.y - bead.x * 0.5) * 6.5 + 0.11 * bead.z);
    vec2 blade = rotateBy(1.55 * cos(phase * 2.0 * PI)) * pivot;
    float rubber = inset(blade - vec2(0.0, 320.0), vec2(4.5,232.0), 3.0);
    float arm = inset(blade - vec2(5.5, 160.0), vec2(4.0,165.0), 3.0);
    c = mix(c, vec3(0.036 + 0.14 * edge(abs(blade.x - 3.0) - 0.7)), edge(min(rubber, arm)));
    float pillar = min(uv.x, 1.0 - uv.x) * out_size.x / scale - (p.y - 88.0) * 0.24;
    if (pillar < 0.0) {
      c = leather(p, 0.92 + 1.38 * exp(pillar * 0.038));
      c *= 1.0 - 0.64 * edge(abs(pillar + 9.0) - 4.0);
      c += vec3(0.20,0.07,0.31) * edge(abs(pillar + 56.0) - 17.0);
    }
    vec2 m = vec2(p.x - 145.0, (uv.y - 1.0) * out_size.y / scale + 66.0);
    float frame = inset(m, vec2(137.0, 37.0), 10.0);
    if (abs(m.x) < 14.0 && m.y > 30.0) c = vec3(0.05);
    if (frame < 8.0) {
      vec3 back = textureLod(mirror, rear + across * m.x * 0.004 + vec3(0.0,m.y * 0.004,0.0), 0.0).rgb;
      vec3 reflection = pow(film(back * mood.w * 1.6), vec3(0.455));
      c = mix(vec3(0.047 + 0.12 * edge(abs(frame - 5.0) - 1.0)), reflection * vec3(0.86,0.95,1.0), edge(frame));
    }
    c = dashBoard(p,c);
  }
  c += (hash12(gl_FragCoord.xy + mod(sun.w, 61.0) * 7.0) - 0.5) * 0.016;
  colour = vec4(c * shade, 1.0);
}
