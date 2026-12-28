uniform vec2 sheet_size;
// The water height and the amount of silt are drawn into one
// displacement map at the simulation resolution, independent of the canvas.
layout(location = 0) in vec4 drop;  // centre.xy, radius, wetness
layout(location = 1) in vec4 wake;  // trail.xy, seed or negative silt, age
out vec2 offset;
flat out vec4 shape;
flat out vec2 variation;

void main() {
  vec2 c = vec2(gl_VertexID % 2, gl_VertexID / 2) * 2.0 - 1.0;
  vec2 trail = wake.xy;
  vec2 box = vec2(drop.z * 1.25 + 1.0) + abs(trail) * 0.5;
  offset = trail * 0.5 + c * box;
  shape = vec4(trail, drop.z, drop.w);
  variation = wake.zw;
  vec2 uv = (drop.xy + offset) / sheet_size + vec2(0.5,0.0);
  gl_Position = vec4(uv*2.0 - 1.0,0.0,1.0);
}
