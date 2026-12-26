layout(location = 0) in vec3 place;
layout(location = 1) in vec4 face;
layout(location = 2) in vec2 spot;
layout(location = 3) in vec4 tint;
layout(location = 4) in uvec4 trait;

uniform vec2 viewport;
uniform mat3 basis;
#ifdef CABIN_DEPTH
uniform bool fromSun;
#else
out vec3 sunshine;
#endif
uniform vec4 driver;
uniform vec4 gaze;
uniform vec3 motion;
uniform vec4 grips;
uniform vec4 gears; // previous gear, next gear, seconds since change, reach
uniform bool columnShift;
uniform vec2 cluster; // seat side, limiter rpm
uniform bool steering;
uniform bool inPanel;

out vec3 position;
out vec3 facing;
out vec3 local;
out vec3 colour;
out vec2 skin;
flat out uvec4 made;

void main() {
  vec3 p = place;
  vec3 n = face.xyz;
  if (steering) {
    float angle = rack(driver.y);
    mat2 turn = rotation(angle);
    vec2 lever = travel(gears.xyz,columnShift);
    vec3 hub = vec3(236.0,-12.0,lever.x);
    if (trait.z == 18u) {
      if (columnShift) {
        gl_Position = vec4(2.0,2.0,2.0,1.0);
        return;
      }
      vec3 joint = vec3(-317.0*cluster.x,-444.0,-65.0);
      vec3 knob = floor_knob(-cluster.x,lever);
      knob.yz = rotation(0.26)*knob.yz;
      move_stick(p,n,knob-joint,247.0,trait.w);
      p += joint;
      p.yz = rotation(-0.26)*p.yz;
      n.yz = rotation(-0.26)*n.yz;
    } else if (trait.z == 17u) {
      parking_lever(p,n,cluster.x,trait.w == 255u);
    } else if (trait.z == 11u) {
      if (!columnShift) {
        gl_Position = vec4(2.0,2.0,2.0,1.0);
        return;
      }
      if (trait.w == 255u) {
        p.xy = rotation(lever.y) * p.xy;
        n.xy = rotation(lever.y) * n.xy;
      }
      if (trait.w != 0u) p += hub;
    } else if (trait.z >= 8u) {
      steer_arm(p,n,trait.zw,spot.y,turn,cluster.x,columnShift,gears,grips,lever);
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
    if (columnShift && p.x < -120.0 && p.x > -196.0) {
      // The switch bank makes way for the shifter on a 601.
      gl_Position = vec4(2.0,2.0,2.0,1.0);
      return;
    }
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
  // The head turns towards the exit. Pan the dashboard in the same
  // camera frame as the projected rain and the blades on the glass.
  mat2 glance = rotation(-atan(gaze.x*0.20));
  mat2 nod = rotation(atan(gaze.y*0.15));
  p.xz = glance*p.xz;
  n.xz = glance*n.xz;
  p.yz = nod*p.yz;
  n.yz = nod*n.yz;
  local = place;
  // Curved acrylic covers are spherical caps of the same curvature
  // in dial space. Keep the centre fixed when mirroring the binnacle.
  if (trait.z == 4u && trait.w == 255u) local.xy = face.xy * vec2(cluster.x,1.0) / 0.15;
  colour = tint.rgb * tint.rgb;
  skin = spot;
  if (cluster.x < 0.0 && (trait.z == 4u || trait.z == 5u)) skin.x = 1.0 - skin.x;
  made = trait;
  position = p;
  facing = n;
  // Orthographic lens into the cockpit. Build it in the local frame
  // so its range is independent of the camera's world coordinates.
  vec3 light = transpose(basis) * sun.xyz * vec3(1.0,1.0,-1.0);
  vec3 x = normalize(cross(light,vec3(0,1,0)));
  vec3 y = cross(x,light);
  vec3 offset = p - vec3(-125.0 * cluster.x,-160.0,655.0);
  vec3 q = vec3(dot(x,offset),dot(y,offset),-dot(light,offset)) / vec3(875,875,1650);
  #ifdef CABIN_DEPTH
  if (fromSun) {
    gl_Position = vec4(q,1.0);
    return;
  }
  #else
  sunshine = 0.5 + 0.5*q;
  #endif
  float scale = min(viewport.y / 720.0, viewport.x / 1050.0);
  vec2 projected = p.xy * 668.0 * scale;
  projected.y += (358.0 * scale - 0.5 * viewport.y) * p.z;
  // Extra height on a portrait screen belongs above and below
  // the dash. Anchor the rear-view mirror to the headlining.
  bool overhead = !steering && trait.z >= 14u && place.y > 140.0;
  projected.y += (overhead ? 1.0 : 0.35)*max(0.0,viewport.y - 720.0*scale)*p.z;
  gl_Position = vec4(projected * 2.0 / viewport, p.z - 400.0, p.z);
}
