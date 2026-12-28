uniform vec2 sheet_size;
// A strip between successive measured positions on the panel.
// Leave room for a soft join with the next length of water.
layout(location = 0) in vec4 path;   // start, displacement
layout(location = 1) in vec4 wet;    // head radius, dirt, ages at both ends
out vec2 across;
out vec2 sheet;
flat out vec4 fill;
flat out float span;

void main() {
  vec2 c = vec2(gl_VertexID%2,gl_VertexID/2);
  span = length(path.zw);
  vec2 along = path.zw/span;
  vec2 side = vec2(along.y,-along.x);
  float width = 0.39*wet.x + 0.57;
  across = mix(vec2(-1.3,-1.37*width),vec2(span+1.3,1.37*width),c);
  sheet = path.xy + along*across.x + side*across.y;
  fill = vec4(width,wet.yzw);
  vec2 st = sheet / sheet_size + vec2(0.5,0.0);
  gl_Position = vec4(st*2.0-1.0,0.0,1.0);
}
