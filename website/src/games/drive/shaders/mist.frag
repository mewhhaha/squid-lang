// Sunlight in the haze. Walk from the eye and ask at every step whether the
// sun gets there, and beams appear between the trees. Half as wide and high.
in vec2 uv;
uniform highp sampler2D depths;
uniform sampler2D chart;
uniform sampler2D clouds;
uniform sampler2DArrayShadow shadows;
layout(location = 0) out vec4 light;

float lit(vec3 p, out float above) {
  vec3 w = p + eye.xyz;
  vec2 key = terrain_uv(w.xz);
  vec2 ground = textureLod(chart, key, 0.0).rg;
  above = w.y - ground.r;
  float hill = smoothstep(-5.0, 0.4, w.y - ground.g);
  float remaining = 1.0;
  float shadow = 0.0;
  float far = length(p);
  for (int ring = 1; ring < 3; ring++) {
    if (far > 1.73 * reach[ring]) continue;
    vec3 s = (sun_lens[ring] * vec4(p,1.0)).xyz * 0.5 + 0.5;
    float weight = remaining * sun_coverage(ring,s,far);
    if (weight > 0.001) {
      shadow += weight * (1.0 - texture(shadows,vec4(s.xy,float(ring),s.z-0.0004)));
      remaining -= weight;
      if (remaining < 0.001) break;
    }
  }
  return hill * (1.0 - shadow);
}
// Vapour drifts along the valley with the rain. Fold in height so
// the horizontal section changes through a column. Both layers move
// by whole texture periods every 1000 seconds, including at a replay cut.
float vapour(vec3 w, float above) {
  if (above > 7.0 || above < -3.0) return 0.0;
  vec2 drift = eye.w * vec2(-0.006,0.003);
  vec2 st = w.xz / 192.0 + drift + w.y*vec2(-0.012,0.006);
  vec2 swirl = textureLod(clouds,st,0.85).rg;
#ifdef LOW_COST
  float billow = swirl.y;
#else
  vec2 fine = w.xz / 56.0 + 4.0*drift + w.y*vec2(0.028,-0.032);
  float billow = textureLod(clouds,fine+0.092*swirl,1.35).b;
#endif
  float ceiling = 1.15+2.17*swirl.y + (billow-0.5)*2.31;
  float layer = (1.0-smoothstep(ceiling-1.6,ceiling+1.85,above))*smoothstep(-3.0,-0.1,above);
  float patchiness = 0.73*swirl.x+0.27*billow;
  return layer*smoothstep(0.51,0.82,patchiness);
}

void main() {
  float depth = textureLod(depths, uv, 0.0).r;
  vec4 q = unlens * vec4(uv * 2.0 - 1.0, depth * 2.0 - 1.0, 1.0);
  vec3 p = q.xyz / q.w;
  float far = length(p);
  vec3 d = p / far;
  float mu = dot(d, sun.xyz);
  float g = 0.72;
  float phase = 0.0796 * (1.0 - g * g) / pow(1.0 + g * g - 2.0 * g * mu, 1.5) + 0.018;
  vec3 c = vec3(0.0);
  float reach_to = min(far, 190.0);
  float turn = scatter(gl_FragCoord.xy, sun.w);
  #ifdef LOW_COST
  const int STEPS = 5;
  #else
  const int STEPS = 16;
  #endif
  float shafts = 0.0;
  float through = 1.0;
  float lifted = 0.0;
  float stride = reach_to / float(STEPS);
  float density = 0.017 + 0.017*weather.y;
  vec3 overcast = from_above(vec3(0,1,0))*vec3(0.31,0.39,0.48);
  float headlights = 0.0;
  vec3 axis = heading[0].xyz;
  vec3 origin = cars[0].xyz - eye.xyz + axis * heading[0].w + normalize(cross(axis,vec3(axis.z,0.0,-axis.x))) * lamps[0].y;
  float near_field = min(55.0, far);
  for (int i = 0; i < STEPS; i++) {
    float t = (float(i) + turn) / float(STEPS);
    vec3 point = d * (t * reach_to);
    float above;
    float sunlit = lit(point, above);
    float water = vapour(point + eye.xyz,above);
    float loss = 1.0-exp(-stride*density*water);
    lifted += through*loss*sunlit;
    shafts += through * sunlit;
    through *= 1.0-loss;
    vec3 pos = d * t * near_field;
    vec3 q = pos - origin;
    float z = dot(q,axis);
    if (z > 0.0) {
      vec3 off = q - z * axis;
      vec2 spread = vec2((length(off.xz) - lamps[0].x) / (0.32+0.34*z), (off.y+0.049*z)/(0.20+0.112*z));
      headlights += exp(-dot(spread,spread)) * beam_clear(shadows,pos,0) / (1.0+z*z*0.039);
    }
  }
  // A little light has scattered more than once, even in deep shade.
  shafts = mix(0.13, 1.0, shafts / float(STEPS));

  float low = exp(-max(eye.y + d.y * reach_to * 0.5 - 6.0, 0.0) / 60.0);
  c += SUN * phase * shafts * (1.0 - exp(-reach_to * 0.0040 * low)) * 0.82;
  c += vec3(1.0,0.78,0.48) * headlights * near_field * (0.008 / float(STEPS));
  c += overcast * (1.0-through) + SUN * phase * lifted * 0.62;
  light = vec4(c, through);
}
