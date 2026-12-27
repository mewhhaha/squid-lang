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
  if (b.x > 7.5 && b.x < 8.5) {
    // The thin blade can turn edge on, even when the camera moves.
    // Pitch comes from the same flutter that changes the drag force.
    float yaw = velocity.w * 39.0 + (velocity.w-0.5) * 7.4 * (1.0-exp(-b.w*2.7));
    vec3 wide = vec3(cos(yaw),0,sin(yaw));
    vec3 stem = vec3(-wide.z*k,s,wide.x*k);
    vec3 normal = cross(stem,wide);
    at = center + (wide*(c.x*0.62) + stem*c.y) * radius;
    float distance_to_eye = length(center);
    float exposed = sunlight(shadows,center,distance_to_eye);
    shape.xy = vec2(abs(normal.y),abs(dot(sun.xyz,normal))*exposed);
    puff.y *= 1.0-smoothstep(21.0,40.0,distance_to_eye);
  }
  lighting = spray_light(shadows,a.xyz);
  gl_Position = lens * vec4(at, 1.0);
}
