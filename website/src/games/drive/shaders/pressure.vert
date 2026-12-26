// A swept contact patch. Clip to the water step so front and rear
// wheels reach a given ripple in the right order after missed frames.
layout(location = 0) in vec4 path;
layout(location = 1) in vec4 tyre;
uniform vec2 centre;
uniform vec2 interval;
out vec2 across;
flat out float span;
flat out float weight;
void main() {
  vec2 slice = clamp((interval - tyre.z) / max(tyre.w-tyre.z,0.0001),0.0,1.0);
  vec2 travel = path.zw-path.xy;
  vec2 base = path.xy-centre + travel*slice.x;
  vec2 forward = travel * (slice.y-slice.x);
  float distance = length(forward);
  if (distance < 0.0001) {
    gl_Position=vec4(3,3,3,1);
    across=vec2(0);
    span=0.0;
    weight=0.0;
    return;
  }
  forward /= distance;
  vec2 side = vec2(forward.y,-forward.x);
  float width = 0.63 * tyre.x;
#ifdef LOW_COST
  width=max(0.134,width);
#endif
  span=distance/width;
  weight=tyre.y;
  vec2 corner=vec2(gl_VertexID%2,gl_VertexID/2);
  across=mix(vec2(-1,-2.8),vec2(span+1.0,2.8),corner);
  vec2 pos=base+width*(forward*across.x+side*across.y);
  gl_Position=vec4(pos/16.0,0.0,1.0);
}
