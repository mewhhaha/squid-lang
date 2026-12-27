// Secondary droplets kicked off the roof and the bonnet by rain.
// Each fragment of the crown starts at the same place and time as
// the ring in coat.glsl. Positions are in metres, velocities in m/s.
uniform highp sampler2D profile_top;
uniform mat4 previous_body;
uniform int vehicle;
uniform float number;
uniform bool inside_car;

vec3 flight(vec3 start,vec3 launch,vec3 air,float k,float age) {
  // Linear drag towards the local airstream and gravity.
  vec3 limit = air-vec3(0,9.81/k,0);
  return start+limit*age+(launch-limit)*((1.0-exp(-k*age))/k);
}

float height_at(vec2 pos) {
  return textureLod(profile_top,0.5+pos*50.0/vec2(textureSize(profile_top,0)),0.0).r;
}

void main() {
  gl_Position = vec4(2.0,2.0,2.0,1.0);
  int cell = gl_InstanceID/3;
  vec4 hit = arrival(vec2(cell%16-8,cell/16-19),number);
  if (hit.w<0.08 || (inside_car && hit.y<1.016)) return;
  vec2 spot = hit.xy;
  float y = height_at(spot);
  if (y<0.55) return;
  vec2 a = vec2(0.018,0), b = a.yx;
  vec2 low = vec2(height_at(spot-a),height_at(spot-b));
  vec2 high = vec2(height_at(spot+a),height_at(spot+b));
  // Discard the discontinuities at glass, panel edges and wheel arches.
  if (any(greaterThan(max(abs(low-y),abs(high-y)),vec2(0.019)))) return;
  vec2 slope = low-high;
  vec3 up = upright[vehicle].xyz;
  vec3 ahead = heading[vehicle].xyz;
  mat3 frame = mat3(cross(up,ahead),up,ahead);
  vec3 n = frame*normalize(vec3(slope.x,0.036,slope.y));
  vec3 anchor = vec3(spot.x,y,spot.y);
  vec3 origin = cars[vehicle].xyz + frame*anchor;
  vec3 start = origin - eye.xyz + n*0.0016;
  float dt = max(0.001,reach.w);
  vec3 prior = (previous_body*vec4(anchor,1.0)).xyz;
  vec3 speed = (origin-prior)/dt;
  float seed = hash12(spot+2.17);
  float part = float(gl_InstanceID%3);
  float pick = hash12(spot.yx+0.367*part);
  float angle = 2.0*PI*(seed+part/3.0+0.075*pick);
  vec3 fling = frame*vec3(cos(angle),0,sin(angle));
  fling = normalize(fling - n*dot(fling,n));
  float drop = 0.0009+0.0023*hit.w*hit.w;
  float terminal = 9.65 - 10.3 * exp(-600.0*drop);
  vec3 launch = n*(terminal*(0.053+0.061*pick))+fling*(0.16+0.34*seed);
  vec3 wind = vec3(1.38,0.0,-0.73)-speed;
  wind *= min(1.0,46.0/max(0.1,length(wind)));
  // Close to the paint, the flow slows and runs along the surface.
  vec3 air = 0.24*(wind-n*dot(wind,n));
  float diameter = drop*(0.25+0.21*(1.0-pick));
  float drag = clamp(0.00039*length(air-launch)/diameter,0.65,7.0);
  vec3 at = flight(start,launch,air,drag,hit.z);
  float rise = dot(at-start,n);
  if (rise<0.0) return;
  vec4 now = lens_still*vec4(at,1.0);
  if (now.w<0.26 || any(greaterThan(abs(now.xy),vec2(now.w*1.1)))) return;
  float fade = 1.0-smoothstep(3.0,9.0,length(at));
  fade *= smoothstep(0.0,0.003,rise)*smoothstep(0.0,0.007,hit.z)*(1.0-smoothstep(0.13,0.176,hit.z));
  vec3 old = flight(start,launch,air,drag,max(0.0,hit.z-dt));
  vec4 back = lens_before*vec4(old+prior-origin,1.0);
  vec4 tail = mix(now,back,min(0.92,0.0036/dt));
  contact = vec4(n,rise+0.0016);
  streak(at,now,tail,diameter,fade*(0.57+0.43*hit.w),0.62+0.55*seed,true);
}
