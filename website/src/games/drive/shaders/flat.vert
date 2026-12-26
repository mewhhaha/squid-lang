// The dashboard: rectangles in pixels, each with a piece of the letters.
layout(location = 0) in vec4 box;
layout(location = 1) in vec4 cut;
layout(location = 2) in vec4 tint;
layout(location = 3) in vec4 more; // what it is, and three numbers for it
uniform vec2 screen;
out vec2 spot;
out vec2 cell;
out vec4 ink;
flat out vec4 how;
flat out vec2 wide;
void main() {
  vec2 c = vec2(gl_VertexID % 2, gl_VertexID / 2);
  spot = c;
  cell = mix(cut.xy, cut.zw, c);
  ink = tint;
  how = more;
  wide = box.zw;
  vec2 pixel = box.xy + box.zw * c;
  if (more.x == 4.0 || more.x == 6.0) {
    pixel.x += more.y * box.w * (0.5 - c.y);
  }
  if (more.x == 3.0) {
    vec2 d = box.zw * c - box.w * 0.5;
    pixel = box.xy + mat2(more.y,more.z,-more.z,more.y) * d;
  }
  vec2 p = pixel / screen * 2.0 - 1.0;
  gl_Position = vec4(p.x, -p.y, 0.0, 1.0);
}
