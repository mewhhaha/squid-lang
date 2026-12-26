// Sunlight in the haze. Walk from the eye and ask at every step whether the
// sun gets there, and beams appear between the trees. Half as wide and high.
in vec2 uv;
uniform highp sampler2D depths;
uniform sampler2D chart;
uniform sampler2DArrayShadow shadows;
uniform samplerCube heaven;
layout(location = 0) out vec4 light;

float lit(vec3 p) {
  vec3 w = p + eye.xyz;
  vec2 key = (w.xz + 1536.0) / 3072.0;
  float hill = smoothstep(-5.0, 0.4, w.y - textureLod(chart, key, 0.0).g);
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
  float through = depth >= 1.0 ? 1.0 : haze(d, far);
  // Haze takes the colour of the sky just above the hills, without its clouds.
  vec3 sky = textureLod(heaven, normalize(vec3(d.x, 0.07 * length(d.xz), d.z)), 5.0).rgb;
  // Away from a low sun that part of the sky is mauve, not green.
  float grey = dot(sky, vec3(0.2126, 0.7152, 0.0722));
  sky = mix(grey * mix(vec3(0.92, 0.94, 1.20), vec3(1.16, 0.97, 0.76), smoothstep(-0.2, 0.7, mu)), sky, smoothstep(0.5, 0.95, mu));
  vec3 c = vec3(0.0);
  float reach_to = min(far, 190.0);
  float turn = scatter(gl_FragCoord.xy, sun.w);
  #ifdef LOW_COST
  const int STEPS = 5;
  #else
  const int STEPS = 16;
  #endif
  float shafts = 0.0;
  float headlights = 0.0;
  vec3 axis = heading[0].xyz;
  vec3 origin = cars[0].xyz - eye.xyz + axis * heading[0].w + normalize(cross(axis,vec3(axis.z,0.0,-axis.x))) * lamps[0].y;
  float near_field = min(55.0, far);
  for (int i = 0; i < STEPS; i++) {
    float t = (float(i) + turn) / float(STEPS);
    shafts += lit(d * t * reach_to);
    vec3 pos = d * t * near_field;
    vec3 q = pos - origin;
    float z = dot(q,axis);
    if (z > 0.0) {
      vec3 off = q - z * axis;
      vec2 spread = vec2((length(off.xz) - lamps[0].x) / (0.32+0.34*z), (off.y+0.049*z)/(0.20+0.112*z));
      headlights += exp(-dot(spread,spread)) * beam_clear(shadows,pos) / (1.0+z*z*0.039);
    }
  }
  // A little light has scattered more than once, even in deep shade.
  shafts = mix(0.13, 1.0, shafts / float(STEPS));

  float low = exp(-max(eye.y + d.y * reach_to * 0.5 - 6.0, 0.0) / 60.0);
  c += SUN * phase * shafts * (1.0 - exp(-reach_to * 0.0040 * low)) * 0.82;
  c += sky * mix(vec3(0.19,0.24,0.28), vec3(0.66), smoothstep(65.0, 370.0, far)) * (1.0 - through);
  c += vec3(1.0,0.78,0.48) * headlights * near_field * (0.008 / float(STEPS));
  light = vec4(c, through);
}
