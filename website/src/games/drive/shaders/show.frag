// From light to a picture, the way film does it.
in vec2 uv;
uniform sampler2D bright;
uniform sampler2D glow_map;
uniform sampler2D metered;
uniform float shade;
uniform vec2 out_size;
layout(location = 0) out vec4 colour;

vec3 film(vec3 c) {
  // Stephen Hill's fit of the ACES curve.
  c = mat3(0.59719, 0.07600, 0.02840, 0.35458, 0.90834, 0.13383, 0.04823, 0.01566, 0.83777) * c;
  c = (c * (c + 0.0245786) - 0.000090537) / (c * (0.983729 * c + 0.4329510) + 0.238081);
  return clamp(mat3(1.60475, -0.10208, -0.00327, -0.53108, 1.10813, -0.07276, -0.07367, -0.00605, 1.07602) * c, 0.0, 1.0);
}
vec3 look(vec2 u) { return textureLod(bright, u, 0.0).rgb; }
void main() {
  vec2 px = size.zw;
  vec2 mid = uv - 0.5;
  // Glass bends red and blue a little differently towards the edge.
  vec2 fringe = mid * dot(mid, mid) * 0.0035;
  vec3 c = vec3(look(uv - fringe).r, look(uv).g, look(uv + fringe).b);
  vec3 soft = (look(uv + vec2(px.x, 0.0)) + look(uv - vec2(px.x, 0.0)) + look(uv + vec2(0.0, px.y)) + look(uv - vec2(0.0, px.y))) * 0.25;
  vec3 crisp = c + (c - soft) * 0.38;
  c = clamp(crisp, min(c, soft) * 0.6, max(c, soft) * 1.35);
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
  c += (hash12(gl_FragCoord.xy + mod(sun.w, 61.0) * 7.0) - 0.5) * 0.016;
  colour = vec4(c * shade, 1.0);
}
