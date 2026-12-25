layout(location = 0) in vec3 place;
layout(location = 1) in vec4 face;
layout(location = 2) in vec2 spot;
layout(location = 3) in vec4 tint;
layout(location = 4) in uvec4 trait;

uniform vec2 viewport;
uniform vec4 driver;
uniform vec3 motion;
uniform bool steering;
uniform bool inPanel;

out vec3 position;
out vec3 facing;
out vec3 local;
out vec3 colour;
out vec2 skin;
flat out uvec4 made;

mat2 rotation(float a) { return mat2(cos(a), sin(a), -sin(a), cos(a)); }

void main() {
  vec3 p = place;
  vec3 n = face.xyz;
  if (steering) {
    mat2 turn = rotation(driver.y * 5.2);
    p.xy = turn * p.xy;
    n.xy = turn * n.xy;
    p.yz = rotation(0.26) * p.yz;
    n.yz = rotation(0.26) * n.yz;
    p += vec3(-139.0, -271.0, 495.0);
  }
  // Tip the top of the instrument faces away from the driver. The
  // co-driver unit also turns inward on its mounting bracket.
  if (inPanel) {
    if (p.x > 40.0) {
      p.xz = vec2(205.0,656.0) + rotation(-0.15) * (p.xz - vec2(205.0,656.0));
      n.xz = rotation(-0.15) * n.xz;
    }
    p.yz = vec2(-248.0,670.0) + rotation(0.13) * (p.yz - vec2(-248.0,670.0));
    n.yz = rotation(0.13) * n.yz;
  }
  // The head moves relative to the column under braking and lateral load.
  p.xz -= clamp(motion.xy, -15.0, 15.0) * vec2(1.65, -1.5);
  p.y += motion.y * 0.75 + 3.0;
  p.xy = rotation(-motion.z * 0.55) * p.xy;
  n.xy = rotation(-motion.z * 0.55) * n.xy;
  local = place;
  colour = tint.rgb * tint.rgb;
  skin = spot;
  made = trait;
  position = p;
  facing = n;
  float scale = min(viewport.y / 720.0, viewport.x / 1050.0);
  vec2 projected = p.xy * 668.0 * scale;
  projected.y += (358.0 * scale - 0.5 * viewport.y) * p.z;
  gl_Position = vec4(projected * 2.0 / viewport, p.z - 400.0, p.z);
}
