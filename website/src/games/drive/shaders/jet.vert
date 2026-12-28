// A short part of a free jet. Preserve its projected width when
// viewed almost end on and keep sub-pixel filaments antialiased.
layout(location = 0) in vec4 near_end;
layout(location = 1) in vec4 far_end;
layout(location = 2) in vec4 delivery;

out vec3 local;
out vec3 ray;
out vec3 spray;
out vec3 ambient;
void main() {
  bool first = gl_VertexID < 2;
  float side = (gl_VertexID & 1) == 0 ? -1.0 : 1.0;
  mat3 frame = chassis_frame();
  vec3 base = cars[0].xyz-eye.xyz;
  vec3 a = base + frame*near_end.xyz;
  vec3 b = base + frame*far_end.xyz;
  vec4 p = lens*vec4(a,1);
  vec4 q = lens*vec4(b,1);
  vec2 step_px = (q.xy*p.w-p.xy*q.w)*size.xy;
  vec2 tangent = step_px/max(length(step_px),0.000001);
  vec2 edge = vec2(-tangent.y,tangent.x);
  float progress = first ? near_end.w : far_end.w;
  float t = first ? delivery.x : delivery.y;
  vec4 clip = first ? p : q;
  float focal = 0.5*size.y*length(vec3(lens[0].y,lens[1].y,lens[2].y));
  float pixel = max(0.00001,clip.w/focal);
  float width = 0.00115+0.013*progress*progress+pixel;
  clip.xy += 2.0*size.zw*clip.w*(side*edge*width/pixel+(first ? -0.22 : 0.22)*tangent);
  gl_Position = clip;
  ray = first ? a : b;
  local = vec3(side*width,progress,pixel);
  spray = vec3(t,delivery.zw);
  ambient = from_above(vec3(0,1,0));
}
