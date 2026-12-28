in vec3 at;
in vec3 facing;
in vec3 colour;
in vec2 pattern;
flat in uvec2 surface;
uniform bool stacked;
uniform highp sampler2D depths;
uniform float braking;
layout(location = 0) out vec4 trace;

void main() {
  // Rails, hills, the player's car and the rest of the real scene
  // occlude the reference. It never writes the world's depth.
  vec4 q = lens * vec4(at,1.0);
  vec2 uv = 0.5 + 0.5*q.xy/q.w;
  if (textureLod(depths,uv,0.0).r < gl_FragCoord.z) discard;
  uint kind = surface.x;
  vec3 n = normalize(facing);
  vec3 v = normalize(-at);
  float edge = 1.0 - clamp(abs(dot(n,v)),0.0,1.0);
  float glint = edge*edge*edge;
  float tone = dot(colour,vec3(0.23,0.67,0.10));
  float light = 0.14 + 0.22*n.y + 0.25*max(dot(n,sun.xyz),0.0);
  float paint = kind == 3u ? 0.68 : 0.11+0.69*tone*tone;
  vec3 rgb = vec3(0.19,0.94,0.64)*(paint*max(light,0.08)+0.085)
           + vec3(0.37,0.75,0.73)*glint;
  float alpha = 0.51+glint*0.41;
  if (kind == 4u) {
    rgb = vec3(0.06,0.27,0.24)*(0.4+glint);
    alpha = 0.30+0.40*glint;
  } else if (kind == 11u && surface.y > 178u) {
    // Match the twin filaments and the separate stop lens on the 601.
    // The amber indicator, reversing light and reflex strip stay dark.
    float lit = stacked && surface.y > 229u ? 0.0 : braking;
    vec2 p = pattern * 2.0 - 1.0;
    if (!stacked) p.x = (abs(p.x)-0.47)*2.1;
    float bulb = 0.36 + 0.64*exp(-1.9*dot(p,p));
    float tail = surface.y > 229u ? 0.46 : 0.06;
    rgb = vec3(1.0,0.048,0.016)*(tail+1.5*lit)*bulb;
    alpha = 0.69+0.31*lit;
  } else if (kind == 5u || kind == 21u) {
    rgb = vec3(0.73,0.90,0.77);
    alpha = 0.78;
  }
  trace = vec4(rgb*alpha,alpha);
}
