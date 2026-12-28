// How much of the sky each place can see, from the depth of what is around it.
in vec2 uv;
uniform highp sampler2D depths;
uniform highp sampler2D faces;
layout(location = 0) out vec4 open;

vec3 place(vec2 u) {
  u = clamp(u, 0.5*size.zw,vec2(1.0)-0.5*size.zw);
  vec4 p = unlens * vec4(u * 2.0 - 1.0, textureLod(depths, u, 0.0).r * 2.0 - 1.0, 1.0);
  return p.xyz / p.w;
}
#ifndef LOW_COST
// Angles above the local tangent at a pair of opposed samples.
// A tilted plane gives equal and opposite angles even when the
// shading normal has been perturbed by a drop of water.
vec2 horizon_pair(vec2 at, vec2 delta, vec3 p, vec3 n, float bias) {
  vec3 a = place(at+delta) - p;
  vec3 b = place(at-delta) - p;
  vec2 span = max(vec2(length(a),length(b)),vec2(0.00001));
  vec2 heights = vec2(dot(a,n),dot(b,n));
  vec2 rise = heights / span;
  // Integrate the cosine-weighted horizon. Let the broad pass
  // account for larger obstructions beyond a few centimetres.
  vec2 above = max(rise-bias/span,0.0);
  vec2 falloff = 1.0-smoothstep(vec2(0.012),vec2(0.044),max(heights,0.0));
  return (above*above*falloff)*smoothstep(0.02,0.19,rise.x+rise.y);
}

float close_visibility(vec2 at, vec3 p, vec3 n, float pixel, float far) {
  float weight = 1.0 - smoothstep(0.0025,0.0095,pixel);
  weight *= 1.0-smoothstep(9.0,16.0,far);
  if (weight <= 0.0) return 1.0;
  // Scale by the size of a pixel at this eye depth. The bias
  // covers depth quantisation without swallowing raised trim.
  float bias = 0.00014 + far*far*0.0000008;
  float core = clamp(0.00170/pixel,1.5,8.0);
  float outer = clamp(0.0088/pixel,3.8,31.0);
  float occlusion = 0.0;
  // Six evenly spaced directions. Start 15 degrees off the axes
  // and hold this pattern still across successive frames.
  vec2 axis = vec2(0.96592583,0.25881905);
  for (int i=0;i<3;i++) {
    vec2 a = horizon_pair(at,round(axis*core)*size.zw,p,n,bias);
    vec2 b = horizon_pair(at,round(axis*outer)*size.zw,p,n,bias);
    // The blocking edge lies between the last free point and the
    // first sample above the plane. Estimate its horizon partway
    // along that interval instead of at the far end of each step.
    vec2 h = max(a,b);
    occlusion += dot(h / (0.27 + 0.73*h),vec2(1.0));
    axis = mat2(0.5,0.8660254,-0.8660254,0.5)*axis;
  }
  return 1.0 - (0.74/6.0) * occlusion * weight;
}
#endif
void main() {
  // Evaluate the ray at a real depth texel centre. At even
  // resolutions the half-size UV would land between two samples.
  vec2 texel = 2.0*floor(gl_FragCoord.xy)+1.5-mod(size.xy,2.0);
  vec2 at = texel*size.zw;
  float d = textureLod(depths, at, 0.0).r;
  if (d >= 1.0) { open = vec4(1.0,60000.0,1.0,1.0); return; }
  vec4 eye_at = unlens * vec4(at*2.0-1.0,d*2.0-1.0,1.0);
  vec3 p = eye_at.xyz/eye_at.w;
  vec3 n = unfold(textureLod(faces, at, 0.0).xy);
  float far = length(p);
  float wide = clamp(0.9 / far * size.y * 0.5, 3.0, size.y * 0.14);
  float turn = scatter(gl_FragCoord.xy, sun.w) * 6.2831853;
  float hidden = 0.0;
  #ifdef LOW_COST
  const int TAPS = 5;
  #else
  const int TAPS = 10;
  #endif
  float jump = scatter(gl_FragCoord.yx + 17.0, sun.w);
  for (int i = 0; i < TAPS; i++) {
    float r = (float(i) + jump) / float(TAPS);
    float a = turn + float(i) * 2.3999632;
    vec2 q = at + round(vec2(cos(a),sin(a))*r*wide)*size.zw;
    vec3 v = place(q) - p;
    float vv = dot(v, v);
    float vn = dot(v, n) - 0.012 * (1.0 + far * 0.08);
    float f = max(1.4 - vv, 0.0);
    hidden += f * f * max(vn, 0.0) / (sqrt(vv) + 0.02);
  }
  float o = clamp(1.0 - hidden * 1.35 / float(TAPS), 0.0, 1.0);
  float contact = 1.0;
  #ifndef LOW_COST
  // One pixel on the plane through the sample, normal to the eye.
  float pixel = 2.0 * size.w * length(unlens[1].xyz) / eye_at.w;
  contact = close_visibility(at,p,n,pixel,far);
  #endif
  // A normalised range would quantise close surfaces to 3.6 mm
  // increments in RGBA16F. Store metres, including the sky sentinel.
  open = vec4(o, min(far,60000.0), contact, 1.0);
}
