// A drop follows a straight path during a short exposure. Use two
// overlapping volumes so the close drops stay dense. Wrap the lattice
// out of sight and keep every drop anchored in the forest as we move.
void main() {
  float id = float(gl_InstanceID);
  bool close = gl_InstanceID % 5 < 2;
  float span = close ? 16.0 : 44.0;
  vec2 seed = vec2(mod(id,127.0), floor(id/127.0));
  vec3 start = vec3(hash12(seed+1.79),hash12(seed.yx+5.23),hash12(seed+12.35));
  float radius = hash12(seed.yx+47.19);
  // 0.9 to 3.2 mm diameter. Larger drops approach terminal speeds
  // near 8 m/s. Quantise the travel to repeat with the 1000 s clock.
  float diameter = mix(0.0009,0.0032,radius*radius);
  float fall = 9.65 - 10.3 * exp(-600.0*diameter);
  vec3 velocity = vec3(1.13 + 0.65*radius,-fall,-0.41-radius*0.52);
  vec3 turns = round(velocity*(1000.0/span))*0.001;
  vec3 gust = vec3(0.39,0.0,-0.25)*sin(2.0*PI*0.157*eye.w);
  vec3 at = span*(fract(start+turns*eye.w+(gust-eye.xyz)/span)-0.5);
  vec4 now = lens_still*vec4(at,1);
  float far = length(at);
  if (now.w < 0.63 || any(greaterThan(abs(now.xy),vec2(now.w*1.30))) ||
      far > span*0.5 || (!close && far < 4.0)) {
    gl_Position = vec4(2.0,2.0,2.0,1.0);
    return;
  }
  // Extend the same population as the shower intensifies. A short
  // fade band avoids switching a whole curtain on at once.
#ifdef LOW_COST
  float layer = id / 3840.0;
#else
  float layer = id / 9600.0;
#endif
  float fade = 1.0 - smoothstep(span*0.36,span*0.5,far);
  fade *= 1.0 - smoothstep(weather.x,weather.x+0.06,layer);
  fade *= close ? smoothstep(0.96,1.85,far) : smoothstep(4.0,7.7,far);

  // The lens matrices include camera motion. Project both ends of a
  // six millisecond exposure, even during a yaw or a roadside pan.
  vec3 speed = span*turns + vec3(0.39,0.0,-0.25)*cos(2.0*PI*0.157*eye.w)*0.98646;
  vec4 old = lens_before*vec4(at-speed*reach.w,1);
  vec4 tail = mix(now,old,min(0.9,0.006/max(0.001,reach.w)));
  streak(at,now,tail,diameter,fade*(0.39+0.20*radius),0.46,false);
}
