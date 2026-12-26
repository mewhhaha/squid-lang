layout(location = 0) in vec3 place;
layout(location = 1) in vec4 face;
layout(location = 2) in vec2 spot;
layout(location = 3) in vec4 tint;
layout(location = 4) in uvec4 trait;

uniform vec2 viewport;
uniform vec4 driver;
uniform vec3 motion;
uniform vec2 cluster; // seat side, limiter rpm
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
    // Compress the last part of the virtual rack so both hands can stay
    // on the rim while the front wheels use their full range of lock.
    float angle = 1.37 * atan(driver.y * 8.3);
    mat2 turn = rotation(angle);
    if (trait.z == 9u) {
      float side = trait.w > 0u ? 1.0 : -1.0;
      vec3 wrist = vec3(turn * vec2(side * 230.0, -0.5), -92.0);
      vec3 elbow = vec3(side * 268.0, -228.0, -310.0);
      // A bend at the wrist keeps the forearm clear of the steering rim.
      vec3 bend = vec3(24.0 * side, 12.0, -104.0);
      float t = place.z;
      vec3 center = mix(wrist, elbow, t) + bend * (t * (1.0-t));
      vec3 axis = normalize(elbow - wrist + bend * (1.0 - 2.0*t));
      vec3 across = normalize(cross(axis,vec3(0,1,0))) * side;
      vec3 forward = cross(across, axis) * side;
      mat2 twist = rotation(angle * side * (1.0-t) * 0.6 - 0.12);
      vec2 d = twist * place.xy;
      vec2 f = twist * n.xy;
      p = center + d.x * across + d.y * forward;
      n = normalize(across * f.x + forward * f.y + axis * n.z);
    } else {
      p.xy = turn * p.xy;
      n.xy = turn * n.xy;
    }
    p.yz = rotation(0.26) * p.yz;
    n.yz = rotation(0.26) * n.yz;
    p += vec3(68.0 * cluster.x, -265.0, 532.0);
  }
  // Tip the top of the instrument faces away from the driver. The
  // co-driver unit also turns inward on its mounting bracket.
  if (inPanel) {
    if (p.x < -202.0) {
      p.xz = vec2(-358.0,656.0) + rotation(0.22) * (p.xz - vec2(-358.0,656.0));
      n.xz = rotation(0.22) * n.xz;
    }
    p.yz = vec2(-248.0,670.0) + rotation(0.13) * (p.yz - vec2(-248.0,670.0));
    n.yz = rotation(0.13) * n.yz;
  }
  // Mirror the dashboard shell for left-hand drive. The controls
  // themselves keep their handedness, as do the printed dial faces.
  if (!steering) {
    p.x *= cluster.x;
    n.x *= cluster.x;
  }
  // The head moves relative to the column under braking and lateral load.
  p.xz -= clamp(motion.xy, -15.0, 15.0) * vec2(1.65, -1.5);
  p.y += motion.y * 0.75 + 3.0;
  p.xy = rotation(-motion.z * 0.55) * p.xy;
  n.xy = rotation(-motion.z * 0.55) * n.xy;
  local = place;
  colour = tint.rgb * tint.rgb;
  skin = spot;
  if (cluster.x < 0.0 && (trait.z == 4u || trait.z == 5u)) skin.x = 1.0 - skin.x;
  made = trait;
  position = p;
  facing = n;
  float scale = min(viewport.y / 720.0, viewport.x / 1050.0);
  vec2 projected = p.xy * 668.0 * scale;
  projected.y += (358.0 * scale - 0.5 * viewport.y) * p.z;
  gl_Position = vec4(projected * 2.0 / viewport, p.z - 400.0, p.z);
}
