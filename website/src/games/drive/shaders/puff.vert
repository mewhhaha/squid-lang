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
flat out vec3 shape;
flat out vec3 lighting;
out vec2 bead;
flat out float exposed_to_sun;

float sunlight(vec3 center, float distance_to_eye) {
  for (int ring=0;ring<2;ring++) {
    vec3 pos = (sun_lens[ring] * vec4(center+sun.xyz*0.03,1)).xyz*0.5+0.5;
    if (sun_coverage(ring,pos,distance_to_eye)>0.3) {
      return texture(shadows,vec4(pos.xy,float(ring),pos.z));
    }
  }
  return 1.0;
}

void main() {
  vec2 c = vec2(gl_VertexID % 2, gl_VertexID / 2) * 2.0 - 1.0;
  spot = c;
  puff = b;
  float s = sin(b.z), k = cos(b.z);
  vec2 q = mat2(k,s,-s,k)*c;
  vec3 center = a.xyz - eye.xyz;
  // Spray can hang in front of very distant scenery. Use the
  // distance to the droplet itself, not the bank behind it.
  puff.y *= haze(center / max(0.001,length(center)), length(center));
  float stretch = 1.0;
  float area = 1.0;
  bool drop = abs(b.x-4.0)<0.5;
  float radius = drop ? a.w*(0.39+0.29*velocity.w) : a.w;
  bead = q;
  exposed_to_sun = 1.0;
  if (drop) exposed_to_sun = sunlight(center,length(center));
  bool chip = b.x > 8.5;
  if ((b.x > 2.5 && b.x < 5.5) || chip) {
    vec4 here = lens_still * vec4(center,1);
    vec4 last = lens_before * vec4(center-velocity.xyz*reach.w,1);
    vec2 shift = here.xy/max(here.w,0.1) - last.xy/max(last.w,0.1);
    vec2 move = shift * size.xy * 0.5;
    float speed = length(move);
    float pixels = radius*size.y*0.86/max(0.1,here.w);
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
  shape = vec3(stretch,area,velocity.w);
  if (b.x > 7.5 && !chip) {
    // The thin blade can turn edge on, even when the camera moves.
    // Pitch comes from the same flutter that changes the drag force.
    float yaw = velocity.w * 39.0 + (velocity.w-0.5) * 7.4 * (1.0-exp(-b.w*2.7));
    vec3 wide = vec3(cos(yaw),0,sin(yaw));
    vec3 stem = vec3(-wide.z*k,s,wide.x*k);
    vec3 normal = cross(stem,wide);
    at = center + (wide*(c.x*0.62) + stem*c.y) * radius;
    float distance_to_eye = length(center);
    float exposed = sunlight(center,distance_to_eye);
    shape.xy = vec2(abs(normal.y),abs(dot(sun.xyz,normal))*exposed);
    puff.y *= 1.0-smoothstep(21.0,40.0,distance_to_eye);
  }
  // Light the suspended water from either side. Brake filaments put a
  // faint red pool into the wake immediately behind the rear wheels.
  vec3 light = vec3(0);
  for (int i=0;i<6;i++) {
    vec3 delta = a.xyz-cars[i].xyz;
    float d2 = dot(delta,delta);
    if (d2>900.0) continue;
    vec3 axis = heading[i].xyz;
    float z = dot(delta,axis);
    vec3 off = delta-axis*z;
    float back = max(0.0,-z-heading[i].w);
    if (z>heading[i].w) {
      vec2 extent = vec2((length(off.xz)-lamps[i].x)/(0.52+z*0.32),(off.y-lamps[i].y+z*0.034)/(0.21+z*0.112));
      light += vec3(1.0,0.74,0.45)*exp(-dot(extent,extent)) * 12.0/(13.0+d2);
    } else if (z < -heading[i].w+0.48) {
      light += vec3(1.0,0.039,0.018) * (0.058+0.32*cars[i].w)/(0.37 + back*back + dot(off,off));
    }
  }
  lighting = light;
  gl_Position = lens * vec4(at, 1.0);
}
