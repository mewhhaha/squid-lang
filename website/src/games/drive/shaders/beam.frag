in vec2 uv;
flat in int vehicle;
flat in vec3 source;
flat in mat3 axes;
flat in vec4 slope;
flat in vec3 limits;
uniform highp sampler2D depths;
uniform sampler2DArrayShadow shadows;
uniform sampler2D clouds;
uniform sampler2D chart;
layout(location = 0) out vec4 light;

// Keep only the positive part of a + b*t along the ray.
void trim(inout vec2 section, float a, float b) {
  if (b > 1.0e-6) section.x = max(section.x, -a/b);
  else if (b < -1.0e-6) section.y = min(section.y, -a/b);
  else if (a < 0.0) section.y = -1.0;
}

// Forward scatter from the two individual lens centres. A broad
// component represents the diffuse light mixed in by the wet road.
// The finite emitting radius (roughly 9 cm) softens the forward peak
// where a sample lands very close to a lamp.
vec2 wet_phase(vec3 p, vec3 d, float half_width) {
  vec2 x = p.x - vec2(half_width,-half_width);
  vec2 cosine = -(x*d.x + dot(p.yz,d.yz)) * inversesqrt(x*x + dot(p.yz,p.yz) + 0.009);
  const float g = 0.59;
  vec2 base = 1.0 + g*g - 2.0*g*cosine;
  return 0.07957747 * (0.32 + 0.68*(1.0-g*g)*inversesqrt(base)/base);
}

float ground_mist(vec3 at) {
  vec3 world = eye.xyz + at;
  float road = textureLod(chart,terrain_uv(world.xz),0.0).r;
  return (0.017 + 0.017*weather.y)*vapour(clouds,world,world.y-road);
}

float head_air(vec3 origin, vec3 d, vec2 section, float jitter, int steps) {
  vec3 ray = axes*d;
  float span = section.y-section.x;
  vec2 ends = max(vec2(0),origin.z+d.z*section);
  float thick = 0.011*weather.w*exp(-max(eye.y-14.0,0.0)*0.009);
#ifdef LOW_COST
  // Inverse distribution for a softened inverse-square falloff.
  float ratio = (ends.x+8.0)/(ends.y+8.0);
  float pool = ground_mist(ray*(section.x+0.38*span));
#else
  // Spend samples near the glass when looking towards the car. When
  // looking forwards from behind, the beam often enters and leaves
  // inside the visible stretch, so ease into both ends of that interval.
  float behind = smoothstep(0.7,1.9,-origin.z);
  float bend = min(0.951,1.34*abs(ends.y-ends.x)/(max(ends.x,ends.y)+10.0));
  bend = mix(bend,0.55,behind);
#endif
  float total = 0.0;
  for (int i=0;i<steps;i++) {
    float t = (float(i)+jitter)/float(steps);
#ifdef LOW_COST
    float divisor = mix(1.0,ratio,t);
    float fraction = t*ratio/divisor;
    float weight = ratio/(divisor*divisor);
#else
    float u = mix(t,t*t*(3.0-2.0*t),behind);
    float skew = d.z>0.0 ? bend : -bend;
    float fraction = u*(1.0-skew*(1.0-u));
    float weight = (1.0+skew*(2.0*u-1.0))*mix(1.0,6.0*t*(1.0-t),behind);
#endif
    float place = section.x + span*fraction;
    vec3 local = origin + d*place;
    float z = local.z;
    float gate = dipped_limit(local.y,z)*smoothstep(0.0,0.22,z);
    if (gate < 0.0001) continue;
    vec3 at = ray*place;
    gate *= beam_clear(shadows,at,vehicle)*dipped_range(vehicle,z);
    if (gate < 0.0001) continue;
    float spread = dipped_spread(z);
    vec2 lobes = beam_lobes(local.x,limits.x,spread);
    vec2 power = dipped_flux(local,limits.x,spread,lobes);
    // Fade the last few percent of the fan before the proxy edge.
    gate *= 1.0-smoothstep(0.83,1.0,abs(local.x)/(slope.x+slope.z*z));
    if (vehicle == 0) gate *= 1.0-smoothstep(31.3,46.0,z);
#ifndef LOW_COST
    float pool = ground_mist(at);
#endif
    // Approximate both legs of the optical path. Localised banks
    // affect extinction over only part of the path to the eye.
    float density = thick*exp(-at.y/45.0);
    float through = exp(-(0.0011 + 0.5*(thick+density) + 0.34*pool)*(place+z));
    total += weight*gate*(density+pool)*through*dot(power,wet_phase(local,d,limits.x));
  }
  return total*span/float(steps);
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
  // The dipped beam fans further downwards than upwards.
  float tilt = front && vehicle < 6 ? DIPPED_DROP : 0.0;
  float height = origin.y + tilt*origin.z;
  float rise = d.y + tilt*d.z;
  trim(section,start.y-height,step_by.y-rise);
  trim(section,start.y+height,step_by.y+rise);
  float span = section.y-section.x;
  if (span <= 0.001) discard;

  float turn = scatter(gl_FragCoord.xy,sun.w+float(vehicle)*8.0);
  #ifdef LOW_COST
  const int STEPS = 5;
  #else
  const int STEPS = 11;
  #endif
  if (front && vehicle < 6) {
    float sum = head_air(origin,d,section,turn,STEPS);
    light = vec4(vec3(1.0,0.78,0.49)*(sum*limits.z),0.0);
    return;
  }
  // The tripods and tail lamps retain their shorter cones.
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
    vec2 spread = vec2(0.26+0.32*z,0.19+0.31*z);
    float y = local.y/spread.y;
    if (abs(y) > 2.45 || abs(local.x) > limits.x + 2.45*spread.x) continue;
    vec2 pair = paired_beams(local.x,limits.x,spread.x);
    float power = (pair.x+pair.y)*exp(-y*y)*(1.0-smoothstep(0.68,1.0,z/limits.y));
    power /= 1.0+1.2*z*z;
    amount += power * (0.47+1.06*t) / (1.0+0.014*weather.w*place);
  }
  vec2 flow = (source.xz + eye.xz)/192.0+vec2(-0.006,0.003)*eye.w;
  float fog = textureLod(clouds,flow+(source.y+eye.y)*vec2(-0.012,0.006),1.0).r;
  float weight = 0.73 + 0.31*weather.x + 0.93*smoothstep(0.48,0.85,fog);
  // The tripods have the stronger forward lobe.
  float phase = 1.0 + (vehicle >= 6 ? 1.9 : 0.39)*pow(max(0.0,-d.z),6.0);
  vec3 tint = vec3(1.0,0.033,0.009)*0.014;
  if (vehicle >= 6) tint = work_colour(vehicle-6) * 0.00124;
  light = vec4(tint*(amount*span/float(STEPS)*phase*weight*limits.z),0.0);
}
