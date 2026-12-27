// From light to a picture, the way film does it.
in vec2 uv;
uniform sampler2D bright;
uniform sampler2D sharp;
uniform highp sampler2D pad_depth;
uniform sampler2D glow_map;
uniform highp sampler2D metered;
uniform samplerCube mirror;
uniform float shade;

layout(location = 0) out vec4 colour;

vec3 look(vec2 u) { return textureLod(bright, u, 0.0).rgb; }
// Trace from air through the parallel faces of the glass into a film
// of water. Its index relative to air alone sets the final direction.
// The curved outer face can send light back into the water.
vec3 through_water(vec3 dry, vec2 at, vec4 bead, vec3 incoming) {
  const float water = 1.333;
  vec3 normal = panel_basis[2];
  vec3 meniscus = normalize(panel_basis * vec3(bead.xy,1.0));
  vec3 inside = refract(incoming,-normal,1.0/water);
  float incidence = max(0.0,dot(inside,meniscus));
  float transmitted = 1.0-water*water*(1.0-incidence*incidence);
  vec3 bounced = reflect(inside,meniscus);
  // A return towards the headlining or dashboard is much darker.
  vec3 reflected = textureLod(mirror,bounced,mood.y*0.52).rgb;
  vec3 back = reflected * mix(0.053,0.72,smoothstep(-0.74,0.07,dot(bounced,normal)));
  vec3 c = back;
  if (transmitted > 0.0) {
    float cosine = sqrt(transmitted);
    vec3 ray = water*inside + (cosine - water*incidence)*meniscus;
    vec4 clip = lens_still * vec4(ray,0.0);
    vec4 base = lens_still * vec4(incoming,0.0);
    vec2 shift = 0.5*(clip.xy/max(0.001,clip.w) - base.xy/base.w);
    vec2 p = at + shift;
    vec2 edge = min(p,1.0-p);
    float field = smoothstep(0.0,0.055,min(edge.x,edge.y))*smoothstep(0.01,0.1,clip.w);
#ifdef GLASS_SAMPLE
    // Each exposure carries one real lens ray. The bloom pass comes
    // after combining the rays, including displaced highlights.
    vec3 light = look(p);
#else
    float blur = smoothstep(0.0,0.13,length(shift));
    vec3 light = mix(look(p),textureLod(glow_map,p,0.0).rgb,blur*0.68);
#endif
    vec3 offscreen = textureLod(mirror,ray,mood.y*0.34).rgb;
    light = mix(offscreen,light,field);
    float lip = smoothstep(0.065,0.7,dot(bead.xy,bead.xy));
    vec3 skylight = from_above(vec3(0,1,0));
    // A small spread of angles around the refracted view gathers
    // skylight at the lip, even between narrow gaps in the trees.
    vec3 up = normalize(vec3(0,1,0)+0.29*sun.xyz);
    float cone = smoothstep(0.0,0.23,dot(up,ray-incoming));
    float glint = max(dot(normalize(incoming+0.256*up),ray),0.0);
    light += skylight * pow(glint,210.0) * (1.7*lip + 1.2*cone);
    light += skylight * (1.28*cone + 0.47*lip) * cone;
    // Average perpendicular and parallel Fresnel reflectance.
    float s = (water*incidence-cosine)/(water*incidence+cosine);
    float t = (incidence-water*cosine)/(incidence+water*cosine);
    c = mix(light,back,0.5*(s*s+t*t));
  }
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
    vec3 axis = incoming/tilt;
    mat3 surface = transpose(panel_basis);
    vec2 u = (surface*(right-axis*dot(n,right))).xy;
    vec2 v = (surface*(up-axis*dot(n,up))).xy;
    vec2 spread = radius / vec2(textureSize(droplets,0));
    // Turn the sample pattern with the long axis of the ellipse
    // on the glass. The two components give its double angle.
    // Ease back to the camera axes for a nearly round footprint.
    float yy = dot(v,v)-dot(u,u);
    float xy = 2.0*dot(u,v);
    vec2 ab = normalize(vec2(yy+sqrt(yy*yy+xy*xy+0.04),xy));
    vec2 x = (ab.x*u-ab.y*v)*spread;
    vec2 y = (ab.y*u+ab.x*v)*spread;
    // Accumulate the change from the dry view. A ray that misses
    // every drop can skip refraction, reflection and sky lookups.
    vec3 total = vec3(0);
    if (wet > 0.0) total = through_water(c,uv,bead,incoming) - c;
    // Six opposite pairs and the centre integrate a uniform disk
    // through degree five. Stagger the offsets along the long axis
    // so a thin expanding rim does not line up with a row of rays.
    const vec2 disk[12] = vec2[12](
      vec2( 0.422023873,  0.144993433),
      vec2(-0.071904322,  0.381082259),
      vec2(-0.826211279,  0.203255743),
      vec2( 0.139465834,  0.847339174),
      vec2(-0.476338629,  0.685883841),
      vec2(-0.716066570, -0.478560341),
      vec2(-0.422023873, -0.144993433),
      vec2( 0.071904322, -0.381082259),
      vec2( 0.826211279, -0.203255743),
      vec2(-0.139465834, -0.847339174),
      vec2( 0.476338629, -0.685883841),
      vec2( 0.716066570,  0.478560341)
    );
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
