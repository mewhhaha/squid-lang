// Water on an exposed pane. All coordinates are in metres, fixed in
// the car, with +y pointing up the glass. xy gives the slope of the cap,
// z its pixel coverage and w the thin film left behind a moving bead.
float pane_mask(float d, float r, float px) {
  return (1.0-smoothstep(r-px,r+px,d))*min(1.0,r/px);
}

vec4 dew(vec2 p, float px) {
  // Surface tension pins small beads. Let them grow and depin at
  // different times so the individual highlights don't flash in step.
  vec2 grid = p*51.0;
  vec2 cell = floor(grid);
  float h = hash12(cell+0.38);
  vec2 q = (fract(grid)-0.18-0.64*vec2(hash12(cell),hash12(cell+2.17)))/51.0;
  float age = fract(eye.w*(0.047+0.091*h)+hash12(cell+0.79));
  float wet = smoothstep(0.10,0.83,0.61*weather.x+h-0.23);
  float r = (0.00052+0.00139*h*h) * (0.72+0.28*smoothstep(0.0,0.35,age));
  q.y *= 1.0-0.23*h;
  vec2 slope = q/r;
  float live = 0.44+0.56*smoothstep(0.0,0.08,min(age,1.0-age));
  return vec4(slope,live*wet*pane_mask(length(q),r,px),0);
}

float run_offset(float bend) {
  return 0.0037*sin(bend) + 0.0016*sin(2.94*bend) + 0.00057*sin(bend*9.3);
}

float run_phase(float y, float travel, float h) {
  float along = travel*(0.39+0.85*h);
  return y+along+0.23*h+0.004*sin(138.0*along+21.0*h);
}

// A heavier drop draws a tapered, winding tail. Moving along a fixed
// path keeps the little beads pinched off the tail stuck to the pane.
vec4 runnel(vec2 p, float px, float travel) {
  float lane = floor(p.x/0.048);
  float h = hash12(vec2(lane,3.83));
  float bend = 36.0*p.y+37.0*h;
  float x = p.x - (lane+0.26+0.48*h)*0.048 + run_offset(bend);
  float path = run_phase(p.y,travel,h);
  float code = hash12(vec2(lane,floor(path/0.162)));
  float y = mod(path,0.162)-0.030-0.043*code;
  float mass = smoothstep(0.32,0.93,code+0.48*weather.x);
  float r = 0.00147+code*0.00212;
  float lengthwise = y*(y>0.0 ? 0.43 : 0.87);
  float width = r*(1.0-0.52*smoothstep(0.0,r*2.9,y));
  vec2 slope = vec2(x,lengthwise) / width;
  float cap = pane_mask(length(vec2(x,lengthwise)),width,px);
  float neck = 0.50+0.50*sin(p.y*860.0+sin(bend*6.1)*2.65);
  float thin = 1.0-smoothstep(0.0,0.018+0.059*code,y);
  float tail = smoothstep(0.0,0.004,y) * thin;
  float strip = r*(0.15+0.22*neck+0.18*thin);
  float trail = pane_mask(abs(x),strip,px)*tail;
  vec2 shape = mix(vec2(x/strip,0.45-neck),slope,cap);
  return vec4(shape,mass*max(cap,trail*(0.48+0.48*neck)),mass*trail);
}

vec4 water_layer(vec4 a, vec4 b) {
  vec4 top = a.z>b.z ? a : b;
  top.w = max(a.w,b.w);
  return top;
}

vec4 wet_pane(vec2 p, float px) {
  vec4 fine = dew(p,px);
  vec4 flow = runnel(p,px,eye.w*0.071);
  fine.z *= 1.0-0.88*flow.w;
  return water_layer(fine,flow);
}

// Airflow pulls long runs towards the rear. Integrate forward travel
// so braking cannot jump a streak backwards. Both views use the same
// paths, including the fixed beads left behind by a departing drop.
vec4 side_water(vec2 p, float px, vec2 track, float speed, float travel) {
  vec2 normal = vec2(-track.y,track.x);
  vec2 path = vec2(dot(p,normal),dot(p,track));
  vec4 run = runnel(path,px,0.0043*travel);
  run.zw *= smoothstep(2.0,13.0,speed);
  run.xy = normal*run.x+track*run.y;
  return water_layer(wet_pane(p,px),run);
}
