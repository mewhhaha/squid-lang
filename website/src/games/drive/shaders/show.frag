// From light to a picture, the way film does it.
in vec2 uv;
uniform sampler2D bright;
uniform sampler2D sharp;
uniform highp sampler2D pad_depth;
uniform sampler2D glow_map;
uniform highp sampler2D metered;
uniform float shade;

layout(location = 0) out vec4 colour;

vec3 look(vec2 u) { return textureLod(bright, u, 0.0).rgb; }
vec3 drop_source(vec2 p, vec2 shift) {
#ifdef GLASS_SAMPLE
  // Each exposure carries one real lens ray. The bloom pass comes
  // after combining the rays, including displaced highlights.
  return look(p);
#else
  float blur = smoothstep(0.0,0.13,length(shift));
  return mix(look(p),textureLod(glow_map,p,0.0).rgb,blur*0.68);
#endif
}

vec3 through_water(vec3 dry, vec2 at, vec4 bead, vec3 incoming) {
  vec3 normal = panel_basis[2];
  vec3 meniscus = normalize(panel_basis * vec3(bead.xy,1.0));
  vec3 inside = refract(incoming,-normal,1.0/WATER_INDEX);
  vec3 c = drop_light(at,incoming,normal,inside,meniscus,bead.xy);
  c = mix(dry,c,bead.z*0.81);
  if (bead.w > 0.0) {
    // Suspended clay extinguishes blue first. Use the path inside
    // the water, which lengthens towards the edge of the glass.
    float depth = bead.w/max(0.55,dot(normal,inside));
    vec3 clear = exp2(-depth*vec3(3.5,5.6,8.9));
    float high = smoothstep(-0.42,0.89,meniscus.y);
    vec3 sky = from_above(vec3(0,1,0));
    vec3 clay = (vec3(0.029,0.012,0.005)+sky*vec3(0.13,0.051,0.018))*(0.39+0.74*high);
    c = mix(clay,c,clear);
  }
  return c;
}

const float glass = 1.52;

float reflectivity(float ca, float cg) {
  float s = (ca-glass*cg)/(ca+glass*cg);
  float p = (glass*ca-cg)/(glass*ca+cg);
  return 0.5*(s*s+p*p);
}

float inside_glass(float ca) {
  return sqrt(1.0-(1.0-ca*ca)/(glass*glass));
}

// The laminated screen reflects a second, slightly displaced image
// at its outer surface. Water has an index closer to that of glass
// than air, so the second return is weaker under a drop.
vec3 dashboard(vec3 transmitted, vec2 centre, float wet, vec3 ray) {
  float ca = clamp(dot(ray,panel_basis[2]),0.0,1.0);
  float cg = inside_glass(ca);
  float inner = reflectivity(ca,cg);
  float outer = inner*(1.0-inner)/(1.0+inner);
  // 4.8 mm laminated plate. The second reflection re-enters the
  // cabin a little further along the glass than the first.
  vec3 walk = (ray-ca*panel_basis[2]) * (0.0096/(glass*cg));
  vec2 edge = 0.5 / vec2(textureSize(sharp,0));
  vec2 tap = clamp(uv*0.5,edge,0.5-edge);
  vec3 first = textureLod(sharp,tap,0.0).rgb;
  float depth = textureLod(pad_depth,tap,0.0).r;
  vec2 at = uv*2.0-1.0;
  float inverse_w = (unlens*vec4(at,2.0*depth-1.0,1.0)).w;
  vec4 q = lens_still * vec4(walk,0.0);
  vec2 shift = (q.xy - at*q.w) * (0.25*inverse_w / (1.0 + inverse_w*q.w));
  vec3 second = textureLod(sharp,clamp(tap+shift,edge,0.5-edge),0.0).rgb;
  vec3 light = inner*first + outer*(1.0-0.88*wet)*second;
  // The meter sees the outside scene before the glass. Adapt to
  // the transmission straight ahead, then let incidence vary over
  // the whole pane, including rays that miss the dashboard.
  vec3 forward = normalize((unlens*vec4(0.0,0.0,0.0,1.0)).xyz);
  float cosine = clamp(dot(forward,panel_basis[2]),0.0,1.0);
  float base = reflectivity(cosine,inside_glass(cosine));
  float gain = (1.0+base) / max(0.72,1.0-base);
  float tint = clamp((1.0-inner-outer)*gain,0.84,1.035);
  vec2 pane = (centre-vec2(0.5,0.0))*vec2(textureSize(droplets,0));
  float half_width = mix(outline.x,outline.y,pane.y/outline.z);
  float margin = min(half_width-abs(pane.x),min(pane.y,outline.z-pane.y));
  return mix(transmitted,transmitted*tint+light*gain,smoothstep(0.0,55.0,margin));
}

#ifdef GLASS_SAMPLE
// A mounted photograph passes through the water before the camera
// accumulates light. A glove between the lens and glass still wins
// the depth test, even when it only covers one edge of the aperture.
void main() {
  vec3 c = look(uv);
  vec2 centre;
  vec4 bead = water_lens(uv,centre);
  if (centre.y > 0.0) {
    vec3 incoming = normalize((unlens*vec4(uv*2.0-1.0,0.0,1.0)).xyz);
    if (bead.z > 0.0) c = through_water(c,uv,bead,incoming);
    c = dashboard(c,centre,bead.z,incoming);
  }
  colour = vec4(c,1.0);
}
#else
void main() {
  vec2 centre = vec2(0);
  vec4 bead = driver.x != 0.0 ? water_lens(uv,centre) : vec4(0);
  vec2 px = size.zw;
  vec2 mid = uv - 0.5;
  // Glass bends red and blue a little differently towards the edge.
  vec2 fringe = mid * dot(mid, mid) * 0.0035;
  vec3 c = vec3(look(uv - fringe).r, look(uv).g, look(uv + fringe).b);
  vec3 soft = (look(uv + vec2(px.x, 0.0)) + look(uv - vec2(px.x, 0.0)) + look(uv + vec2(0.0, px.y)) + look(uv - vec2(0.0, px.y))) * 0.25;
  // Sharpen gravel and bark without a dark fringe around rooflines,
  // lettering or thin branches against the bright sky.
  vec3 contrast = abs(c-soft)/(c+soft+0.014);
  float line = max(contrast.x,max(contrast.y,contrast.z));
  vec3 crisp = c + (c - soft) * (0.41*(1.0-smoothstep(0.065,0.39,line)));
  c = clamp(crisp, min(c, soft) * 0.6, max(c, soft) * 1.35);
  if (driver.x != 0.0 && centre.y > 0.0) {
    vec3 incoming = normalize((unlens*vec4(uv*2.0-1.0,0.0,1.0)).xyz);
    float wet = bead.z;
#ifdef LOW_COST
    if (wet > 0.0) c = through_water(c,uv,bead,incoming);
#else
    // Focus stays on the road. A point on the windscreen covers
    // a fraction of the pupil, even next to a dry centre ray.
    vec3 n = panel_basis[2];
    float tilt = max(dot(n,incoming),0.10);
    vec3 right = normalize(unlens[0].xyz);
    vec3 up = normalize(unlens[1].xyz);
    // Project the pupil onto the raked glass along the centre ray.
    // Rays converge at the focus distance, so the footprint contracts
    // slightly with distance to the pane. Coordinates are millimetres.
    float depth = to_glass/tilt * dot(incoming,normalize(cross(right,up)));
    float focus = 9.0 + 0.42*abs(driver.w);
    float radius = 1.65 * clamp(1.0-abs(depth)/focus,0.0,1.0);
    vec2 spread = radius / vec2(textureSize(droplets,0));
    mat2 ellipse = pupil_axes(incoming,tilt,panel_basis,right,up);
    vec2 x = ellipse[0]*spread;
    vec2 y = ellipse[1]*spread;
    // Accumulate the change from the dry view. A ray that misses
    // every drop can skip refraction, reflection and sky lookups.
    vec3 total = vec3(0);
    if (wet > 0.0) total = through_water(c,uv,bead,incoming) - c;
    for (int i=0; i<12; ++i) {
      vec4 spot = film_sample(centre+x*disk[i].x+y*disk[i].y);
      if (spot.z <= 0.0) continue;
      total += through_water(c,uv,spot,incoming) - c;
      wet += spot.z;
    }
    c += total / 13.0;
    wet /= 13.0;
#endif
    // The second reflection in the laminated pane sees the same
    // fraction of water as the view through the glass.
    c = dashboard(c,centre,wet,incoming);
  }
  vec3 halo = textureLod(glow_map, uv, 0.0).rgb;
  c = mix(c, halo, 0.055);
  float gain = lens_gain(metered);
  c *= mood.w * gain * (1.0 - 0.825 * dot(mid, mid));
  // Shadows lean to blue and lights to gold.
  float bright_by = dot(c, vec3(0.2126, 0.7152, 0.0722));
  c *= mix(vec3(0.962, 1.015, 1.05), vec3(1.076, 1.0, 0.926), smoothstep(0.0, 0.35, bright_by));
  c = film(c);
  c = mix(vec3(dot(c, vec3(0.2126, 0.7152, 0.0722))), c, 1.022);
  c = pow(max(c, 0.0), vec3(1.0 / 2.2));
  c += (hash12(gl_FragCoord.xy + mod(sun.w, 61.0) * 7.0) - 0.5) * 0.016;
  colour = vec4(c * shade, 1.0);
}
#endif
