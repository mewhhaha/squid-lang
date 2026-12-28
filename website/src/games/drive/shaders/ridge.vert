uniform vec2 sheet_size;
// The direction of each strip is chosen so the water is always
// on the leading side of the rubber, including on the way back.
layout(location = 0) in vec4 ends;
layout(location = 1) in vec4 area;
out vec2 section;
out vec2 pane;
out float lip;

void main() {
  vec2 c = vec2(gl_VertexID%2,gl_VertexID/2);
  vec2 along = normalize(ends.zw-ends.xy);
  vec2 side = vec2(along.y,-along.x);
  float limit = 0.7 + 4.7*sqrt(max(area.x,area.y));
  lip = mix(0.7,limit,c.y);
  section = mix(area.xz,area.yw,c.x);
  pane = mix(ends.xy,ends.zw,c.x) + side*lip;
  vec2 uv = pane / sheet_size + vec2(0.5,0.0);
  gl_Position = vec4(uv*2.0-1.0,0.0,1.0);
}
