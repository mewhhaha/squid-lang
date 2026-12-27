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
  for (int i = 0; i < STEPS; i++) {
    float t = (float(i) + turn) / float(STEPS);
    vec3 point = d * (t * reach_to);
    float above;
    float sunlit = lit(point, above);
    float water = vapour(clouds,point + eye.xyz,above);
    float loss = 1.0-exp(-stride*density*water);
    lifted += through*loss*sunlit;
    shafts += through * sunlit;
    through *= 1.0-loss;
  }
  // A little light has scattered more than once, even in deep shade.
  shafts = mix(0.13, 1.0, shafts / float(STEPS));

  float low = exp(-max(eye.y + d.y * reach_to * 0.5 - 6.0, 0.0) / 60.0);
  c += SUN * phase * shafts * (1.0 - exp(-reach_to * 0.0040 * low)) * 0.82;
  c += overcast * (1.0-through) + SUN * phase * lifted * 0.62;
  light = vec4(c, through);
}
