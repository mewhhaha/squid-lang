// A curved sheet with one fold along its midrib. Six stations along
// the stem and four across it. Each leaf has its own pitch, twist and
// previous pose, including when it sticks to a moving windscreen.
layout(location = 0) in vec4 pivot;
layout(location = 1) in vec4 wide;
layout(location = 2) in vec4 stem;
layout(location = 3) in vec4 last;
layout(location = 4) in vec4 old_wide;
layout(location = 5) in vec4 old_stem;
out vec3 at;
out vec3 axis;
out vec2 spot;
flat out vec3 leaf;
out vec4 now;
out vec4 before;

vec3 bend(vec4 origin, vec4 a, vec3 b, vec2 q, out vec3 n) {
  vec3 face = cross(a.xyz,b);
  float skew = old_stem.w-0.5;
  float width = 0.62+0.13*skew;
  // The edges curl away from the stem. Let the halves twist in
  // opposite directions. A damp leaf pressed flat retains its rib.
  float x = q.x;
  float y = q.y;
  float twist = skew * 0.87;
  float arch = abs(x)*0.45 + x*x*0.52 + y*y*0.48 + x*y*twist;
  float dx = sign(x)*0.45 + 1.04*x + y*twist;
  float dy = 0.96*y + x*twist;
  n = face-a.w*(a.xyz*(dx/width) + b*dy);
  return origin.xyz-eye.xyz + origin.w * (a.xyz*(width*x) + b*y + face*(a.w*arch));
}

void main() {
  vec2 q = vec2(gl_VertexID%5,gl_VertexID/5)/vec2(2.0,3.0)-1.0;
  vec3 unused;
  at = bend(pivot,wide,stem.xyz,q,axis);
  vec3 old = bend(last,old_wide,old_stem.xyz,q,unused);
  spot = q;
  leaf = vec3(stem.w,old_stem.w,wide.w);
  now = lens_still*vec4(at,1);
  before = lens_before*vec4(old,1);
  gl_Position = lens * vec4(at,1);
}
