// A drop follows a straight path during a short exposure. Use two
// overlapping volumes so the close drops stay dense. Wrap the lattice
// out of sight and keep every drop anchored in the forest as we move.
uniform sampler2DArrayShadow shadows;
out vec2 across;
flat out vec2 shift;
flat out vec4 glow_of_drop;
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
  vec2 trail = (now.xy/now.w-tail.xy/tail.w)*size.xy*0.5;
  float pixels = length(trail);
  vec2 axis = pixels>0.001 ? trail/pixels : vec2(0,-1);
  vec2 corner = vec2(gl_VertexID%2,gl_VertexID/2)*2.0-1.0;
  float height = length(vec3(lens_still[0].y,lens_still[1].y,lens_still[2].y))*size.y*0.5;
  float width = diameter*height/now.w;
  float spread = 0.93+0.38*width+0.5/now.w;
  vec2 offset = (axis*corner.y + vec2(axis.y,-axis.x)*corner.x)*spread;
  gl_Position = corner.y>0.0 ? now : tail;
  gl_Position.xy += 2.0*offset*size.zw*gl_Position.w;
  across = corner;
  shift = 0.5*((lens*vec4(at,1)).xy-now.xy)/now.w;
  // Backlit drops scatter toward the driver. Other cars can light
  // the shower from the side or tint it red while braking.
  float forward = max(0.0,dot(at/far,sun.xyz));
  vec3 colour = from_above(vec3(0,1,0))*0.46;
  colour += SUN*sunlight(shadows,at,far)*(0.12+1.6*pow(forward,27.0));
  colour += 8.5*spray_light(shadows,eye.xyz+at);
  // A fast or unresolved streak spreads the same light over more
  // pixels. Fade the widest near-camera drops out of focus.
  float coverage = min(1.0,width/spread)*inversesqrt(1.0+pixels/(1.2+width));
  glow_of_drop = vec4(colour,fade*coverage*(0.39+0.20*radius));
}
