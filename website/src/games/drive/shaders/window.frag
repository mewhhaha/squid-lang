// Forward glass over the lit cockpit. Test the opaque depth before
// blending so a pillar or the rear wiper hides the glass behind it.
in vec3 at;
in vec3 local;
in vec3 facing;
in vec3 face_local;
in vec2 skin;
uniform samplerCube mirror;
uniform highp sampler2D depths;
uniform sampler2D clouds;
layout(location = 0) out vec4 light;

void main() {
  float depth = texelFetch(depths, ivec2(gl_FragCoord.xy), 0).r;
  if (gl_FragCoord.z > depth + 0.000001) discard;
  vec3 d = normalize(at);
  vec3 n = normalize(facing + vec3(0.0, (local.y - 1.07) * 0.34, 0.0));
  float nv = clamp(dot(n, -d), 0.0, 1.0);
  float fresnel = 0.062 + 0.938 * pow(1.0 - nv, 5.0);
  float drops = texture(clouds, skin * vec2(5.2, 1.3)).r;
  vec3 reflection = textureLod(mirror, reflect(d,n), 0.63 + drops * 0.84).rgb;
  vec2 edge = min(skin, 1.0 - skin);
  float seal = 1.0 - smoothstep(0.014, 0.032, min(edge.x,edge.y));
  float heater = 0.0;
  if (face_local.z < -0.5) {
    float pitch = local.y * 24.0;
    heater = (1.0 - smoothstep(0.015,0.015+fwidth(pitch),abs(fract(pitch) - 0.5)))
       * (1.0 - smoothstep(4.0, 9.0, length(at)));
  }
  float alpha = mix(clamp(0.28 + fresnel + drops * 0.12,0.18,0.94),1.0,seal);
  vec3 c = reflection * (fresnel / alpha) + vec3(0.004,0.011,0.016) + heater * vec3(0.058,0.032,0.016);
  light = vec4(mix(c,vec3(0.006),seal), alpha);
}
