in vec2 spot;
in vec2 cell;
in vec4 ink;
flat in vec4 how;
flat in vec2 wide;
uniform sampler2D letters;
uniform sampler2DArray materials;
layout(location = 0) out vec4 colour;
void main() {
  float a = ink.a;
  if (how.x == 4.0) {
    // The 8 by 8 atlas has 88-pixel caps and a 20-pixel distance range.
    // Always use level zero. Area filtering a signed field blurs the
    // counters in a small lap time.
    float d = textureLod(materials, vec3(cell,13.0), 0.0).r;
    float soft = clamp(3.2 / wide.y, 0.007, 0.44);
    float body = smoothstep(how.z - soft, how.z + soft, d);
    float shadow = smoothstep(0.13,0.5,d) * how.w;
    float coverage = max(body,shadow);
    colour = vec4(ink.rgb * (body / max(0.001,coverage)), a * coverage);
    return;
  }
  if (how.x == 5.0) {
    float fade = 1.0 - smoothstep(how.y,0.5,length(spot-0.5));
    colour = vec4(ink.rgb, a * fade);
    return;
  }
  if (how.x == 6.0) {
    vec2 d = min(spot,1.0-spot)*wide;
    colour = vec4(ink.rgb,a*min(1.0,min(d.x,d.y)));
    return;
  }
  if (how.x < 0.5) {
    float d = texture(letters, cell).r;
    float soft = max(fwidth(d) * 0.75, 0.01);
    float body = smoothstep(0.5 - soft, 0.5 + soft, d);
    float shade = smoothstep(0.20, 0.62, d) * 0.45;
    colour = vec4(ink.rgb * body, a * max(body, shade));
    colour.rgb = colour.a > 0.0 ? ink.rgb * body / max(body, shade) : vec3(0.0);
    return;
  }
  if (how.x < 1.5) {
    // A rounded panel. how.y: its corners, in pixels.
    vec2 q = abs(spot - 0.5) * wide - wide * 0.5 + how.y;
    float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - how.y;
    colour = vec4(ink.rgb, a * clamp(0.5 - d, 0.0, 1.0));
    return;
  }
  // Part of a ring. how.yz: where it starts and ends; how.w: how thick.
  vec2 q = (spot - 0.5) * wide;
  if (how.x == 3.0) {
    q.x = max(0.0,abs(q.x) - (wide.x - wide.y) * 0.5);
    colour = vec4(ink.rgb, a * clamp((how.w + 1.0) * 0.5 - length(q), 0.0, 1.0));
    return;
  }
  float r = length(q);
  float outer = wide.x * 0.5 - 1.0;
  float body = clamp(outer - r + 0.5, 0.0, 1.0) * clamp(r - outer + how.w + 0.5, 0.0, 1.0);
  float turn = atan(q.x, -q.y);
  body *= clamp((turn - how.y) * r + 0.5, 0.0, 1.0) * clamp((how.z - turn) * r + 0.5, 0.0, 1.0);
  colour = vec4(ink.rgb, a * body);
}
