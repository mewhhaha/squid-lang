// From light to a picture, the way film does it.
in vec2 uv;
uniform sampler2D bright;
uniform sampler2D glow_map;
uniform sampler2D metered;
uniform float shade;

layout(location = 0) out vec4 colour;

vec3 look(vec2 u) { return textureLod(bright, u, 0.0).rgb; }
void main() {
  float scale = min(out_size.y / 720.0, out_size.x / 1050.0);
  vec2 p = (uv - vec2(0.5, 0.0)) * out_size / scale;
  vec2 pane = vec2(p.x * seat, p.y);
  vec4 bead = driver.x > 0.5 ? water_lens(pane) : vec4(0);
  bead.x *= seat;
  vec2 glass = clamp(uv - bead.xy * vec2(0.042,0.068),0.0,1.0);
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
  vec2 vel = vec2(0.17,1.0) + (p-vec2(0,355)) * driver.w * 0.000050;
  vec2 rain = vec2(p.x-p.y*vel.x, p.y) + vec2(eye.w * 14.0, eye.w * (713.0+driver.w*1.2));
  vec2 cell = rain / vec2(12.0, 92.0);
  float ice = hash12(floor(cell));
  vec2 line = (fract(cell) - vec2(0.15+0.70*hash12(floor(cell)+13.0),0.5))*vec2(12,92);
  float streak = edge(abs(line.x)-0.21) * smoothstep(0.77,1.0,ice);
  c += streak * (0.094 + driver.w * 0.0016) * edge(abs(line.y)-6.0-9.0*ice);
  if (driver.x > 0.5) {
    // Reflected sky at the lower lip and a dark rim on the upper side.
    // Nearby lights refract into small highlights in the rain.
    float scuttle = 1.0 - smoothstep(232.0,328.0,p.y);
    c = mix(c,vec3(0.30,0.31,0.32),scuttle*0.10);
    vec2 n = bead.xy;
    float rim = dot(n,n);
    float glint = max(0.0,1.0-2.6*length(n-vec2(-0.175,-0.61)));
    float sky = smoothstep(0.18,0.72,-n.y+0.30*n.x);
    c *= 1.0 - 0.22*bead.z - 0.35*rim - max(n.y,0.0)*0.28;
    c += vec3(0.75,0.86,1.0) * (0.44*sky+0.52*glint*glint+0.045*bead.z);
    c += 0.24*min(vec3(1.0),halo)*rim;
    vec3 clay = vec3(0.178,0.108,0.066) * (0.73 + 0.42*sky + 0.54*rim);
    c = mix(c,clay,bead.w * (0.89 - 0.35*glint));
    float filmLeft = residue(pane-vec2(-185.0,154.0),551.0);
    float filmRight = residue(pane-vec2(318.0,164.0),573.0);
    c += max(filmLeft,filmRight) * (vec3(0.019,0.022,0.025)+min(halo,vec3(1.0))*0.038);
    c = sweep(c,pane-vec2(-185.0,154.0),551.0);
    c = sweep(c,pane-vec2(318.0,164.0),573.0);
    vec2 m = vec2(p.x + 242.0 * seat, (uv.y - 1.0) * out_size.y / scale + 66.0);
    m.y -= 0.044 * m.x * seat;
    m.x *= 1.0 + m.y * 0.00078;
    float frame = inset(m, vec2(137.0, 37.0), 10.0);
    if (abs(m.x) < 14.0 && m.y > 30.0) c = vec3(0.05);
    if (frame < 8.0) {
      vec3 back = textureLod(mirror, rear + across * m.x * 0.004 + vec3(0.0,m.y * 0.004,0.0), 0.0).rgb;
      vec3 reflection = pow(film(back * mood.w * 1.6), vec3(0.455));
      c = mix(vec3(0.046 + (0.08 + 0.06 * m.y / 44.0) * edge(abs(frame - 5.0) - 1.4)), reflection * vec3(0.86,0.95,1.0), edge(frame));
    }
  }
  c += (hash12(gl_FragCoord.xy + mod(sun.w, 61.0) * 7.0) - 0.5) * 0.016;
  colour = vec4(c * shade, 1.0);
}
