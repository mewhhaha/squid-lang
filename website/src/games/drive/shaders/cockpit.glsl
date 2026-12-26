uniform vec4 driver; // in seat, steering angle, revs, metres/second
uniform vec2 out_size;
uniform sampler2D droplets;
uniform highp sampler2D depths;
uniform float to_glass;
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
  if (driver.x < 0.0) {
    // The shoulder camera sees the wheel, hands and helmet in front
    // of the windscreen. The opaque depth decides which rays reach it.
    float z = textureLod(depths,at,0.0).r;
    vec4 hit = unlens*vec4(at*2.0-1.0,2.0*z-1.0,1.0);
    if (dot(hit.xyz,panel_basis[2]) < to_glass*hit.w) return vec4(0);
  }
  vec2 stepBy = 1.0 / vec2(textureSize(droplets,0));
  centre = p * stepBy + vec2(0.5,0.0);
  return film_sample(centre);
}
