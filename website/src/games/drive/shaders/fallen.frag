// Both sides pass light. Use the same leaf specimens and atlas as
// the forest floor. Sample the colour and its relief at the same mip.
in vec3 at;
in vec3 axis;
in vec2 spot;
flat in vec3 leaf;
in vec4 now;
in vec4 before;
uniform sampler2DArray materials;
layout(location = 0) out vec4 out_tint;
layout(location = 1) out vec4 out_face;
layout(location = 2) out vec2 out_drift;

void main() {
  float seed = leaf.y;
  float variety = fract(seed*31.7);
  // The neighbouring specimen reaches under the stem in the second
  // rectangle. Clip its diagonal before the alpha test, including
  // the exposed bark below the tip of the first stem.
  vec2 texel = variety < 0.5
      ? vec2(829.0,590.0) + spot * vec2(128.0,-198.0)
      : vec2(346.0,620.0) + spot * vec2(145.0,-211.0);
  bool neighbour = variety < 0.5
      ? texel.y > 756.0 && texel.x > 848.0
      : texel.x < 0.80*texel.y-333.0 || (texel.y>769.0 && texel.x<0.54*texel.y-63.0);
  vec4 blade = texture(materials,vec3(texel/1024.0,12.0));
  vec3 n = normalize(axis);
  if (dot(n,at)>0.0) n = -n;
  // Resolve the relief of the branching veins when the leaf is
  // close. Reduce the perturbation away from the centre of its blade.
  float relief = dot(blade.rgb,vec3(0.18,0.64,0.18));
  vec3 a = dFdx(at), b = dFdy(at);
  vec3 u = cross(b,n), v = cross(n,a);
  float det = dot(a,u);
  vec3 slope = (u*dFdx(relief)+v*dFdy(relief))*sign(det);
  float trim = smoothstep(0.62,0.97,blade.a);
  n = normalize(n - 0.00058*trim*slope/max(abs(det),1e-10));
  float cutoff = 0.35+0.63*(1.0-leaf.x);
  if (neighbour || blade.a < cutoff || leaf.x < 0.01) discard;
  float wet = clamp(1.0-leaf.z*5.0,0.0,1.0);
  vec3 dye = mix(vec3(1.05,0.18,0.035),vec3(2.05,0.78,0.124),seed);
  vec3 colour = blade.rgb*blade.rgb*dye*(1.06-0.18*wet);
  float rough = clamp(0.47+0.16*relief-0.16*wet-0.11*mood.x,0.19,0.63);
  out_tint = vec4(sqrt(clamp(colour,0.0,1.0)),0.96);
  out_face = vec4(fold(n),rough,2.14);
  out_drift = before.w>0.01 ? (now.xy/now.w-before.xy/before.w)*0.5 : vec2(0);
}
