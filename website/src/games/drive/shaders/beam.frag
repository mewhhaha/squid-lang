in vec2 uv;
flat in int vehicle;
flat in vec3 source;
flat in mat3 axes;
flat in vec4 slope;
flat in vec3 limits;
uniform highp sampler2D depths;
uniform sampler2DArrayShadow shadows;
uniform sampler2D clouds;
layout(location = 0) out vec4 light;

// Keep only the positive part of a + b*t along the ray.
void trim(inout vec2 section, float a, float b) {
  if (b > 1.0e-6) section.x = max(section.x, -a/b);
  else if (b < -1.0e-6) section.y = min(section.y, -a/b);
  else if (a < 0.0) section.y = -1.0;
}

void main() {
  float depth = textureLod(depths,uv,0.0).r;
  vec4 q = unlens*vec4(uv*2.0-1.0,depth*2.0-1.0,1.0);
  vec3 p = q.xyz/q.w;
  float far = length(p);
  vec3 ray = p/far;
  vec3 d = ray*axes;
  vec3 origin = -source*axes;
  bool front = limits.y > 6.0;
  vec2 section = vec2(0,far);
  trim(section,origin.z,d.z);
  trim(section,limits.y-origin.z,-d.z);
  vec2 start = slope.xy + slope.zw*origin.z;
  vec2 step_by = slope.zw*d.z;
  trim(section,start.x-origin.x,step_by.x-d.x);
  trim(section,start.x+origin.x,step_by.x+d.x);
  trim(section,start.y-origin.y,step_by.y-d.y);
  trim(section,start.y+origin.y,step_by.y+d.y);
  float span = section.y-section.x;
  if (span <= 0.001) discard;

  // Dipped beams travel parallel to the grade and just below the
  // horizon. The two lobes merge as they widen. Take more samples
  // at the bright, narrow end closest to the lenses.
  float turn = scatter(gl_FragCoord.xy,sun.w+float(vehicle)*8.0);
  #ifdef LOW_COST
  const int STEPS = 5;
  #else
  const int STEPS = 11;
  #endif
  float amount = 0.0;
  for (int i=0;i<STEPS;i++) {
    float t = (float(i)+turn)/float(STEPS);
    float fraction = t*(0.47+0.53*t);
    float place = mix(section.x,section.y,d.z>0.0 ? fraction : 1.0-fraction);
    vec3 local = origin+d*place;
    float z = local.z;
    if (vehicle >= 6) {
      float gate = flood_light(shadows,ray*place,vehicle-6);
      amount += gate*(0.47+1.06*t) / ((1.0+dot(local,local))*(1.0+0.014*weather.w*place));
      continue;
    }
    vec2 spread = front ? vec2(0.224+0.27*z,0.162+0.098*z) : vec2(0.26+0.32*z,0.19+0.31*z);
    float y = (local.y + (front ? 0.046*z : 0.0))/spread.y;
    if (abs(y) > 2.45 || abs(local.x) > limits.x + 2.45*spread.x) continue;
    vec2 pair = paired_beams(local.x,limits.x,spread.x);
    float power = (pair.x+pair.y)*exp(-y*y)*(1.0-smoothstep(0.68,1.0,z/limits.y));
    if (front) power *= beam_clear(shadows,ray*place,vehicle)/(1.0+0.039*z*z);
    else power /= 1.0+1.2*z*z;
    amount += power * (0.47+1.06*t) / (1.0+0.014*weather.w*place);
  }
  vec2 flow = (source.xz + eye.xz)/192.0+vec2(-0.006,0.003)*eye.w;
  float fog = textureLod(clouds,flow+(source.y+eye.y)*vec2(-0.012,0.006),1.0).r;
  float weight = 0.73 + 0.31*weather.x + 0.93*smoothstep(0.48,0.85,fog);
  // A beam viewed almost head-on scatters more light toward the eye.
  float phase = 1.0 + (front ? 1.9 : 0.39)*pow(max(0.0,-d.z),6.0);
  vec3 tint = front ? vec3(1.0,0.76,0.446)*0.0085 : vec3(1.0,0.033,0.009)*0.014;
  if (vehicle >= 6) tint = work_colour(vehicle-6) * 0.00124;
  light = vec4(tint*(amount*span/float(STEPS)*phase*weight*limits.z),0.0);
}
