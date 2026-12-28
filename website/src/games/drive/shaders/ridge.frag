in vec2 section; // cross-section in mm², suspended dirt in the same units
in vec2 pane;
in float lip;
layout(location = 0) out vec2 layer;

void main() {
  // The rubber is 1.4 mm wide where it contacts the screen. A bank
  // with a parabolic free surface has area height * width / 3.
  float water = max(0.00001,section.x);
  float mud = clamp(section.y/water,0.0,1.0);
  float ripple = sin(dot(pane,vec2(0.21,0.38))) + 0.47*sin(dot(pane,vec2(0.69,-0.41)));
  float width = sqrt(water)*(3.92+0.46*ripple);
  float u = max(0.0,1.0-(lip-0.7)/width);
  float height = (3.0*water/width) * u*u;
  layer = vec2(1.0,mud)*(height/2.4);
}
