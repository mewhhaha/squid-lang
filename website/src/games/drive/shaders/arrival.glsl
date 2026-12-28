// A 125 mm square of exposed paint. The fragment and vertex stages
// must agree on the time, the impact point and the amount of water.
uint shower_seed(uint h) {
  h = (h ^ (h>>16u))*0x7feb352du;
  h = (h ^ (h>>15u))*0x846ca68bu;
  return h ^ (h>>16u);
}

vec4 arrival(vec2 cell,float number) {
  uvec2 c = uvec2(cell+vec2(8,19));
  uint key = shower_seed(c.x + (c.y<<4u) + (uint(number)<<10u));
  float cycles = float(480u + (key&1023u));
  float phase = eye.w*(cycles*0.001) + float(key>>16u)/65536.0;
  float age = fract(phase)*(1000.0/cycles);
  if (age>0.176) return vec4(0.0);
  uint serial = uint(mod(floor(phase),cycles));
  uint event = shower_seed(key ^ (serial*0x9e3779b9u));
  float fraction = float((event>>20u)&63u)/64.0;
  float density = 1.0-smoothstep(0.58*weather.x,0.58*weather.x+0.12,fraction);
  float size = float(event>>26u)/63.0;
  vec2 spot = vec2(event&1023u,(event>>10u)&1023u)*(0.58/1023.0)+0.21;
  return vec4((cell+spot)*0.125,age,(0.36+0.64*size)*density);
}
