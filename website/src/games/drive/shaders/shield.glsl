#define HELMET_LIGHT

// Intersect the actual display glass (cabin.display). A steep grazing
// angle exposes the bezel, not the next instrument in the atlas.
bool on_dial(vec3 p, vec3 d, float side, float spread, float index, out vec4 pick) {
  vec3 centre = index == 0.0 ? vec3(88.0,-225.0,685.5) : vec3(-358.0,-236.0,654.5);
  float span = index == 0.0 ? 121.0 : 120.0;
  if (d.z < 0.025 || p.z >= centre.z) return false;
  float t = (centre.z-p.z)/d.z;
  vec2 hit = (p.xy+t*d.xy-centre.xy)/vec2(2.0*span,span);
  float edge = 0.5-max(abs(hit.x),abs(hit.y));
  if (edge <= 0.0) return false;
  vec2 uv = hit*vec2(-side,1.0)+0.5;
  float pixels = clamp(256.0*t*spread/(span*d.z),1.0,32.0);
  float gain = (index == 0.0 ? 1.0 : 0.875)*smoothstep(0.0,max(0.04,pixels/256.0),edge);
  pick = vec4((uv.x+index)*0.5,uv.y,log2(pixels),sqrt(gain));
  return true;
}

// The steering rim is an ellipse swept around the shaft. Project its
// depth along the ray at the point where it crosses the wheel plane.
// Turn the palm swells with the wheel, just as in cabin.wheel.
float at_wheel(vec3 p,vec3 d,float side,float angle,float spread) {
  p -= steering_hub(side);
  p.yz = rotation(-column_rake)*p.yz;
  d.yz = rotation(-column_rake)*d.yz;
  if (d.z <= 0.02 || p.z >= 0.0) return 1.0;
  float t = -p.z/d.z;
  vec2 q = p.xy+t*d.xy;
  float r = max(0.001,length(q));
  float slope = dot(q/r,d.xy)/d.z;
  float palm = 1.0-smoothstep(0.04,0.26,abs((rotation(angle)*q).y/r-0.3));
  float width = length(vec2(0.0185+0.005*palm,0.021*slope));
  float rim = abs(r-0.175+0.003*palm)-width;
  float soft = max(0.0015,t*spread*0.52/d.z);
  return smoothstep(-soft,soft,min(rim,r-0.051));
}
// The shift bar sits just above the main display. Integrate the
// round LEDs over the angular footprint, including subpixel lights.
vec3 on_shift_bar(vec3 p,vec3 d,float spread,vec2 rpm) {
  if (d.z <= 0.02 || p.z >= 683.0) return vec3(0.0);
  float t = (683.0-p.z)/d.z;
  vec2 q = p.xy+t*d.xy-vec2(88.0,-158.0);
  float size = clamp(t*spread*0.5/d.z,0.25,28.0);
  if (abs(q.x)>75.0+size || abs(q.y)>3.5+size) return vec3(0.0);
  float gain = min(1.0,12.25/(size*size));
  float radius = max(size,3.5);
  float aa = min(size,3.5);
  vec3 power = vec3(0.0);
  for (int i=0;i<14;i++) {
    float gap = length(q-vec2((float(i)-6.5)*11.0,0.0));
    float cover = gain*(1.0-smoothstep(radius-aa,radius+aa,gap));
    vec3 lamp = shift_light(float(i)/13.0,rpm.x,rpm.y);
    power += lamp*lamp*cover;
  }
  return power;
}

bool dial_ray(vec3 p,vec3 d,float side,float spread,vec2 rpm,bool columnShift,out vec4 pick) {
  p.x *= side;
  d.x *= side;
  p = p*1000.0-panel_offset;
  p.yz = panel_pivot+rotation(-panel_tilt)*(p.yz-panel_pivot);
  d.yz = rotation(-panel_tilt)*d.yz;
  if (on_dial(p,d,side,spread,0.0,pick)) return true;
  vec3 leds = on_shift_bar(p,d,spread,rpm);
  if (dot(leds,leds)>0.0) {
    pick = vec4(leds,-1.0);
    return true;
  }
  // Transform the eye back into the original display dimensions.
  // The trip computer on the column-shift car has its own bracket.
  if (columnShift) p = trip_centre + (p-small_trip)/small_scale;
  mat2 aim = rotation(-trip_tilt(columnShift));
  p.xz = trip_pivot+aim*(p.xz-trip_pivot);
  d.xz = aim*d.xz;
  return on_dial(p,d,side,spread,1.0,pick);
}

// The lighting pass already uses all sixteen fragment samplers.
// Carry the window fraction with the material. For the tiny images
// of the LCDs, instead pass their colour in 5:8:5. After tagging the
// driver the half float is in [-32,-16], with a step of 1/64.
float dial_colour(vec3 lcd) {
  vec2 bits = floor(clamp(lcd.rb,0.0,1.0)*31.0+0.5);
  return 14.0+dot(bits,vec2(32.0,1.0))/64.0;
}
