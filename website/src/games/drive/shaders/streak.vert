uniform vec2 sheet_size;
// A narrow strip follows the rubber around its own pivot. The longest
// allowed trace subtends 0.62 radians, split into twelve short chords.
layout(location=0) in vec4 band;   // pivot, radius, half width
layout(location=1) in vec4 swipe;  // start, end, remaining water, silt
out vec2 mark;
flat out vec4 liquid;
void main(){
  float t=float(gl_VertexID/2) / 12.0;
  float side=float(gl_VertexID%2)*2.0-1.0;
  float angle=mix(swipe.x,swipe.y,t);
  vec2 p=band.xy+vec2(sin(angle),cos(angle))*(band.z+band.w*side);
  mark=vec2(t,side);
  liquid=vec4(band.z,band.w,swipe.zw);
  vec2 uv=p/sheet_size+vec2(0.5,0);
  gl_Position=vec4(uv*2.0-1.0,0.0,1.0);
}
