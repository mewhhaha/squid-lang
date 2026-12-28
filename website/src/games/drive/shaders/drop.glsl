// The flat layer of glass is parallel on both sides. The ratio from
// air to the water determines the angle just inside the curved cap.
const float WATER_INDEX = 1.333;
uniform samplerCube mirror;
// Racing glass reads the resolved frame. The windscreen pass can
// also use bloom for a highly deflected ray after the shutter closes.
vec3 drop_source(vec2 p, vec2 shift);

vec3 drop_light(vec2 at, vec3 incoming, vec3 normal, vec3 inside, vec3 meniscus, vec2 slope) {
  const float water = WATER_INDEX;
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
    vec3 light = drop_source(p,shift);
    vec3 offscreen = textureLod(mirror,ray,mood.y*0.34).rgb;
    light = mix(offscreen,light,field);
    float lip = smoothstep(0.065,0.7,dot(slope,slope));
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
  return c;
}

// Project a circular pupil onto a wet pane. In a photograph the
// camera already supplies an individual position on that disk.
mat2 pupil_axes(vec3 incoming, float tilt, mat3 panel_basis, vec3 right, vec3 up) {
  vec3 n = panel_basis[2];
  vec3 axis = incoming/tilt;
  mat3 surface = transpose(panel_basis);
  vec2 u = (surface*(right-axis*dot(n,right))).xy;
  vec2 v = (surface*(up-axis*dot(n,up))).xy;
  // Turn the sample pattern with the long axis of the ellipse
  // on the glass. The two components give its double angle.
  // Ease back to the camera axes for a nearly round footprint.
  float yy = dot(v,v)-dot(u,u);
  float xy = 2.0*dot(u,v);
  vec2 ab = normalize(vec2(yy+sqrt(yy*yy+xy*xy+0.04),xy));
  return mat2(ab.x*u-ab.y*v,ab.y*u+ab.x*v);
}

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
