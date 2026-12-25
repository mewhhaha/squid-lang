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
  for (int ring = 1; ring < 3; ring++) {
    vec3 s = (sun_lens[ring] * vec4(p, 1.0)).xyz * 0.5 + 0.5;
    if (all(lessThan(abs(s.xy - 0.5), vec2(0.49)))) return hill * texture(shadows, vec4(s.xy, float(ring), s.z - 0.0004));
  }
  return hill;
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
  const int STEPS = 14;
  float shafts = 0.0;
  for (int i = 0; i < STEPS; i++) {
    float t = (float(i) + turn) / float(STEPS);
    shafts += lit(d * t * reach_to);
  }
  shafts /= float(STEPS);
  float near_through = haze(d, reach_to);
  float low = exp(-max(eye.y + d.y * reach_to * 0.5 - 6.0, 0.0) / 60.0);
  c += SUN * phase * shafts * (1.0 - exp(-reach_to * 0.0011 * low)) * 1.5;
  c += sky * (1.0 - through) * mix(0.55, 0.85, smoothstep(300.0, 5000.0, far));
  light = vec4(c, through * near_through);
}
