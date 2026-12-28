in vec3 at;
in vec3 normal;
in vec3 albedo;
in vec2 finish;
uniform sampler2DArrayShadow shadows;
uniform vec4 glass_plane;
uniform mat4 model;
uniform vec2 foot;
uniform vec3 uphill;
uniform vec3 outline;
layout(location = 0) out vec4 glow_of_pad;

// Follow direct light back out through the tapered windscreen. The
// sun map contains a closed silhouette, so test occlusion just beyond
// the pane. A patch under the roof sees only the diffuse sky.
float through_glass(float depth) {
  float cosine = dot(glass_plane.xyz,sun.xyz);
  if (cosine <= 0.02) return 0.0;
  vec3 sill = (model * vec4(0.0,foot,1.0)).xyz - eye.xyz;
  vec3 hit = at + sun.xyz * (depth / cosine) - sill;
  float rise = dot(hit,uphill);
  float span = mix(outline.x,outline.y,rise/outline.z);
  float side = abs(dot(hit,cross(uphill,glass_plane.xyz)));
  float margin = min(span-side,min(rise,outline.z-rise));
  if (margin <= 0.0) return 0.0;
  vec3 outside = hit + sill + 0.06 * sun.xyz;
  return smoothstep(0.0,0.027,margin) * sunlight(shadows,outside,length(outside));
}

void main() {
  float depth = glass_plane.w - dot(glass_plane.xyz,at);
  vec3 to_eye = normalize(2.0 * glass_plane.w * glass_plane.xyz - at);
  vec3 n = normalize(normal);
  float nv = dot(to_eye,n);
  if (depth <= 0.0 || nv <= 0.0) discard;
  float nl = max(0.0,dot(n,sun.xyz));
  float nh = max(0.0,dot(n,normalize(sun.xyz+to_eye)));
  float r = max(0.28,finish.x);
  float r4 = r*r*r*r;
  float a = nh*nh*(r4-1.0)+1.0;
  float d = r4 / (PI*a*a);
  float open = finish.y * smoothstep(0.0,0.09,depth);
  vec3 sky = from_above(n) * open;
  vec3 c = sky * albedo;
  float sheen = 0.034 + 0.20*pow(1.0-nv,5.0);
  c += sky * sheen * (0.25+0.40*max(0.0,n.y));
  c += through_glass(depth) * nl * SUN * (albedo/PI + 0.015*d);
  glow_of_pad = vec4(c,1.0);
}
