uniform vec2 sheet_size;
// The annular sheet and the broken rim are written into the same
// height field as the beads. Units are millimetres on the windscreen.
layout(location = 0) in vec4 strike; // origin, maximum radius, crest height
layout(location = 1) in vec4 spray; // tangential drift, seed or dirt, age/life
out vec2 offset;
flat out vec4 wave;
flat out vec2 shape;

void main() {
  vec2 c = vec2(gl_VertexID % 2, gl_VertexID / 2) * 2.0 - 1.0;
  float t = spray.w;
  float spread = sqrt(clamp(t*3.1,0.0,1.0));
  float radius = strike.z * (0.13+0.87*spread);
  // An oblique impact throws a taller lip downrange. It also
  // displaces the centre of the splash along the glass.
  vec2 centre = strike.xy + radius * spray.xy * (0.46+0.45*t);
  offset = c * (radius*1.63 + 2.0);
  shape = vec2(radius,strike.w);
  wave = spray;
  vec2 st = (centre+offset) / sheet_size + vec2(0.5,0.0);
  gl_Position = vec4(st*2.0 - 1.0,0.0,1.0);
}
