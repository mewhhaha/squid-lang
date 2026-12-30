// Suspended spray and larger particles under gravity. The centre moves
// in world space. Project its velocity over the shutter interval so a
// fast flung drop catches the headlight as a short streak.
layout(location = 0) in vec4 a;
layout(location = 1) in vec4 b;
layout(location = 2) in vec4 velocity;
uniform vec3 right;
uniform vec3 up;
uniform sampler2DArrayShadow shadows;
out vec2 spot;
out vec4 puff;
out vec3 at;
flat out vec4 shape;
flat out vec3 lighting;
out vec2 bead;
flat out float exposed_to_sun;

void main() {
  int corner = gl_VertexID % 4;
  vec2 c = vec2(corner % 2,corner / 2) * 2.0 - 1.0;
  spot = c;
  puff = b;
  bool plume = b.x < 2.5;
  float seed = velocity.w;
  vec3 center = a.xyz - eye.xyz;
  vec3 speed_world = velocity.xyz;
  float radius = a.w;
  // The plume has a fixed bearing in b.z. Its texture still turns
  // slowly as it mixes into the air, independently of the grains.
  float angle = plume ? seed*(2.0*PI)+b.w*(0.25+0.4*seed) : b.z;
#ifndef LOW_COST
  int grain = gl_VertexID / 4;
  if (grain > 0) {
    float t = b.w;
    float d2 = dot(center,center);
    if (!plume || t >= 0.36 || d2 > 400.0) {
      gl_Position = vec4(-2,-2,0,1);
      return;
    }
    // A fixed sample of each ejection. Sorting, replaying or moving
    // the camera must not re-roll the direction of a flying grain.
    seed = hash12(vec2(seed*389.0,float(grain)));
    vec4 r = fract(vec4(83.21,17.35,47.11,119.67)*seed);
    bool wet = b.x > 0.5 && b.x < 1.5;
    bool soil = b.x > 1.5;
    float life = 0.16 + 0.20*r.z;
    if (t >= life) {
      gl_Position = vec4(-2,-2,0,1);
      return;
    }
    // Undo the mist's drag, then integrate the grain from that same
    // contact patch under gravity and a different linear drag law.
    vec3 wind = vec3(0.27,0.18,0.0)/2.8;
    vec3 launch = wind + (velocity.xyz-wind)*exp(2.8*t);
    vec3 offset = (launch-velocity.xyz)/2.8 +wind*t;
    vec2 side = vec2(cos(b.z),sin(b.z));
    float flow = clamp(length(launch.xz)*0.20,0.35,2.1);
    float kick = (0.32+2.6*r.x*r.x)*flow;
    vec2 across = side*kick+vec2(-side.y,side.x)*((r.y-0.5)*1.67*flow);
    vec3 v = vec3(launch.x*0.49+across.x,0.48+launch.y*(0.32+1.23*r.z),launch.z*0.49+across.y);
    float drag = wet ? 3.8 : 1.2;
    vec3 terminal = vec3(0.31,-9.81/drag,0.12);
    float loss = exp(-drag*t);
    vec3 travel = terminal*t+(v-terminal)*((1.0-loss)/drag);
    center += travel-offset;
    speed_world = terminal+(v-terminal)*loss;
    float fade = (1.0-smoothstep(121.0,400.0,d2))*(1.0-smoothstep(life*0.61,life,t));
    fade *= smoothstep(0.0,0.014,t)*smoothstep(-0.055,0.013,travel.y);
    float strength = min(1.0,10.0*b.y+0.21);
    puff.x = wet ? 4.0 : soil ? 3.0 : 5.0;
    puff.y = fade*strength*(wet ? 0.95 : soil ? 0.89 : 0.72);
    angle = seed*6.2831853+t*(18.0+25.0*r.x);
    puff.z = angle;
    radius = (wet ? 0.0086 : soil ? 0.0092 : 0.0065)*(0.40+0.60*r.w*r.w);
  }
#endif
  float s = sin(angle), k = cos(angle);
  vec2 q = mat2(k,s,-s,k)*c;
  // Spray can hang in front of very distant scenery. Use the
  // distance to the droplet itself, not the bank behind it.
  puff.y *= haze(center / max(0.001,length(center)), length(center));
  float stretch = 1.0;
  float area = 1.0;
  float pixels = 0.0;
  bool drop = abs(puff.x-4.0)<0.5;
  if (drop) radius *= 0.39+0.29*seed;
  bead = q;
  exposed_to_sun = 1.0;
  if (drop) exposed_to_sun = sunlight(shadows,center,length(center));
  bool steam = b.x > 9.5;
  bool chip = b.x > 8.5 && !steam;
  if (steam) {
    // Stretch along the spacing of the slowing wisps, independently
    // of camera motion and shutter speed. Keep projected mass fixed.
    vec2 gap = vec2(dot(right,velocity.xyz), dot(up,velocity.xyz));
    float spacing = length(gap);
    if (spacing > 0.0001) {
      vec2 along = gap/spacing;
      float span = min(0.53,1.3*spacing)/max(0.01,radius);
      stretch = sqrt(1.0+span*span);
      q = mat2(along,vec2(-along.y,along.x))*vec2(c.x*stretch,c.y);
      puff.y /= stretch;
    }
  }
  if ((puff.x > 2.5 && puff.x < 5.5) || chip) {
    vec4 here = lens_still * vec4(center,1);
    vec4 last = lens_before * vec4(center-speed_world*reach.w,1);
    vec2 shift = here.xy/max(here.w,0.1) - last.xy/max(last.w,0.1);
    vec2 move = shift * size.xy * 0.5;
    float speed = length(move);
    pixels = radius*size.y*0.86/max(0.1,here.w);
    area = min(1.0,pixels*pixels * 1.83);
    radius = max(radius,here.w/size.y*(chip ? 1.4 : 0.83));
    if (chip) area = min(1.0,1.3*pixels);
    if (speed>0.42) {
      vec2 along = move/speed;
      stretch = 1.0+min(5.5,speed*mood.z*0.39/max(pixels,1.0));
      if (chip) {
        float shutter = min(1.0,0.011/max(reach.w,0.001));
        stretch = 1.0+min(10.0,0.42*speed*shutter/max(pixels,1.4));
      }
      mat2 trail = mat2(along,vec2(-along.y,along.x));
      q = trail*vec2(c.x*stretch,c.y);
      bead = trail*c;
    }
  }
  at = center + (right*q.x+up*q.y)*radius;
  shape = vec4(stretch,area,seed,pixels);
  lighting = spray_light(shadows,center+eye.xyz);
  gl_Position = lens * vec4(at, 1.0);
}
