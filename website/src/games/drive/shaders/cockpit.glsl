// The mirrors use the dash coordinates. The rain uses the sloping panel.
uniform vec4 driver; // in seat, steering angle, revs, metres/second
uniform sampler2D rearview;
uniform vec3 motion;
uniform vec2 out_size;

float inset(vec2 p, vec2 halfSize, float r) {
  vec2 q = abs(p) - halfSize + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}
float edge(float d) { return 1.0 - smoothstep(-0.9, 0.9, d); }

uniform sampler2D droplets;
uniform float seat;
uniform mat3 panel_view;
uniform mat3 panel_basis;
uniform vec3 outline; // sill and roof half-widths, distance between them

// The central difference of the summed water heights gives one smooth
// optical surface. The trail is much shallower than the bead pulling it.
vec4 film_sample(vec2 st) {
  vec2 layer = textureLod(droplets,st,0.0).rg;
  if (layer.x<0.004) return vec4(0);
  vec2 a = vec2(textureLodOffset(droplets,st,0.0,ivec2(-1,0)).r,
                textureLodOffset(droplets,st,0.0,ivec2(0,-1)).r);
  vec2 b = vec2(textureLodOffset(droplets,st,0.0,ivec2(1,0)).r,
                textureLodOffset(droplets,st,0.0,ivec2(0,1)).r);
  // Close to the perimeter the outer sample can miss the whole
  // cap. Lean towards the one-sided derivative on the wet side.
  vec2 outer = smoothstep(vec2(0.0),vec2(0.065),a+b-2.0*layer.x);
  vec2 slope = (a-b)*(1.0+0.69*outer);
  // Heights are encoded in units of 2.4 mm. The stencil spans 2 mm.
  return vec4(slope * 1.2, smoothstep(0.004,0.096,layer.x), smoothstep(0.018,0.41,layer.y));
}

vec4 water_lens(vec2 at, out vec2 centre) {
  centre = vec2(0);
  vec3 ray = panel_view * vec3(at*2.0-1.0,1.0);
  vec2 p = ray.xy / max(0.001,ray.z);
  float limit = mix(outline.x,outline.y,p.y/outline.z);
  if (ray.z<=0.0 || p.y<=0.0 || p.y>=outline.z || abs(p.x)>=limit) return vec4(0);
  vec2 stepBy = 1.0 / vec2(textureSize(droplets,0));
  centre = p * stepBy + vec2(0.5,0.0);
  return film_sample(centre);
}

float segment(vec2 p, vec2 a, vec2 b) {
  vec2 d = b - a;
  return length(p-a-d*clamp(dot(p-a,d)/dot(d,d),0.0,1.0));
}

// The centre and outside mirrors sample different angular ranges of
// the same exposure. A little light from hot bulbs spreads in the glass.
vec3 silver(vec2 ray, float exposure) {
  vec2 st = ray / vec2(2.30,0.46) + 0.5;
  vec3 c = textureLod(rearview,st,0.0).rgb;
  // Diffusion in the glass and the driver's eye. Average radiance
  // before tone mapping so the halo dims as a lamp recedes.
  float lod = log2(float(textureSize(rearview,0).y)/96.0);
  vec3 near = textureLod(rearview,st,1.8+lod).rgb;
  vec3 far = textureLod(rearview,st,3.8+lod).rgb;
  c = 0.93*c + 0.07*near;
  c += max(near-vec3(0.9),vec3(0.0))*0.14 + max(far-vec3(0.21),vec3(0.0))*0.16;
  return pow(film(c * exposure),vec3(0.455))*vec3(0.86,0.96,1.0);
}

vec3 inside_mirror(vec3 c, vec2 m, float exposure) {
  m.y -= 0.044*m.x*seat;
  m.x *= 1.0 + m.y*0.00078;
  float frame = inset(m,vec2(137.0,37.0),10.0);
  if (abs(m.x)<12.0 && m.y>30.0) c = vec3(0.034 + 0.065*smoothstep(8.5,12.0,abs(m.x)));
  if (frame > 10.0) return c;
  vec2 sight = m * 0.00485;
  sight += vec2(-motion.x, motion.y) * 0.00155;
  vec3 back = silver(sight,exposure);
  // Rubber seal and a rear diagonal brace either side. The clear
  // centre leaves a following car's headlights unobstructed.
  float edgeBar = abs(abs(m.x) - (122.0 - 0.40*m.y));
  float seal = max(edge(edgeBar-2.65), edge(m.y+32.0));
  back = mix(back,vec3(0.030,0.036,0.042),seal*0.93);
  float heat = abs(fract((m.y-0.017*m.x)/10.0)-0.5);
  back *= 1.0 - 0.086*(1.0-smoothstep(0.01,0.09,heat));
  back += vec3(0.014,0.017,0.021) * smoothstep(-21.0,38.0,m.y);
  float bevel = 0.10*edge(abs(frame-5.0)-1.0) + 0.06*edge(abs(frame-1.6)-0.48);
  vec3 housing = vec3(0.042 + bevel*(0.78+0.009*m.y));
  return mix(c,mix(housing,back,edge(frame)),edge(frame-8.0));
}

vec3 wing_mirror(vec3 c, vec2 p, float exposure) {
  vec2 m = p - vec2(563.0,298.0);
  m += vec2(motion.x*seat*1.08,-motion.y*0.42);
  m.y -= 0.054 * m.x;
  m.x -= m.y*0.12;
  m.y *= 1.0-0.0015*m.x;
  float frame = inset(m,vec2(63.0,32.0),12.0);
  float bracket = segment(m,vec2(-111.0,-54.0),vec2(-36.0,-28.0));
  c = mix(c,vec3(0.033,0.034,0.041),edge(bracket-9.4));
  if (frame > 13.0) return c;
  vec2 sight = vec2((0.55+m.x*0.0058)*seat,m.y*0.0058-0.006);
  vec3 back = silver(sight,exposure*1.04);
  back += vec3(0.018,0.026,0.035);
  float lip = edge(abs(frame-5.8)-1.36);
  float upper = smoothstep(13.0,40.0,m.y);
  vec3 housing = vec3(0.056,0.062,0.071) * (0.63+upper*1.53+lip*0.91);
  housing += 0.17 * upper*edge(abs(frame-8.0)-0.79);
  return mix(c,mix(housing,back,edge(frame)),edge(frame-9.7));
}
