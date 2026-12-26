// From light to a picture, the way film does it.
in vec2 uv;
uniform sampler2D bright;
uniform sampler2D glow_map;
uniform sampler2D metered;
uniform samplerCube mirror;
uniform float shade;

layout(location = 0) out vec4 colour;

vec3 look(vec2 u) { return textureLod(bright, u, 0.0).rgb; }
// Trace from air through the parallel faces of the glass into a film
// of water. Its index relative to air alone sets the final direction.
// The curved outer face can send light back into the water.
vec3 through_water(vec3 dry, vec2 at, vec4 bead) {
  const float water = 1.333;
  vec3 incoming = normalize((unlens*vec4(at*2.0-1.0,0.0,1.0)).xyz);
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
    float blur = smoothstep(0.0,0.13,length(shift));
    vec3 light = mix(look(p),textureLod(glow_map,p,0.0).rgb,blur*0.68);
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
  float sky = smoothstep(-0.66,0.51,meniscus.y);
  vec3 clay = vec3(0.024,0.009,0.004) * (0.65+0.58*sky);
  c = mix(c,clay,bead.w*0.91);
  return mix(dry,c,bead.z*0.81);
}

void main() {
  float scale = min(out_size.y / 720.0, out_size.x / 1050.0);
  vec2 p = (uv - vec2(0.5, 0.0)) * out_size / scale;
  vec2 centre;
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
  if (bead.z > 0.0) {
    vec3 drop = through_water(c,uv,bead);
#ifndef LOW_COST
    // Focus stays on the road. Approximate a small aperture by
    // sampling the surrounding cap as well as the centre ray.
    vec2 spread = vec2(0.51) / vec2(textureSize(droplets,0));
    vec3 rim = vec3(0);
    for (int i=0; i<4; i++) {
      vec2 around = vec2((i&1)==0 ? -1.0 : 1.0,(i&2)==0 ? -1.0 : 1.0);
      vec4 spot = film_sample(centre+around*spread);
      rim += spot.z>0.0 ? through_water(c,uv,spot) : c;
    }
    drop = mix(drop,rim*0.25,0.72);
#endif
    c = drop;
  }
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
  if (driver.x > 0.5) {
    float scuttle = 1.0 - smoothstep(232.0,328.0,p.y-0.35*max(0.0,out_size.y/scale-720.0));
    c = mix(c,vec3(0.30,0.31,0.32),scuttle*0.10);
  }
  c += (hash12(gl_FragCoord.xy + mod(sun.w, 61.0) * 7.0) - 0.5) * 0.016;
  colour = vec4(c * shade, 1.0);
}
