in vec2 across;
in vec2 sheet;
flat in vec4 fill;
flat in float span;
layout(location = 0) out vec2 layer;

void main() {
  float t = clamp(across.x/span,0.0,1.0);
  float age = mix(fill.z,fill.w,t);
  // Pinch the film into small deposits as the last of it drains.
  // Vary the width in pane coordinates to keep the pearls stationary.
  float textureAt = sin(sheet.x*0.32 + sheet.y*0.68);
  textureAt += 0.63*sin(sheet.y*0.39-sheet.x*0.59);
  float pin = smoothstep(-0.74,1.36,textureAt);
  float width = fill.x * (0.87+0.36*pin) * (1.0-age*(0.78-0.64*pin));
  float profile = across.y / max(0.1,width);
  float depth = sqrt(max(0.0,1.0-profile*profile)) * (0.10+0.135*width);
  depth *= smoothstep(-1.3,1.3,min(across.x,span-across.x));
  depth *= 1.0-smoothstep(0.045+0.51*pin,0.51+0.49*pin,age);
  layer = vec2(1.0,fill.y) * (depth/2.4);
}
