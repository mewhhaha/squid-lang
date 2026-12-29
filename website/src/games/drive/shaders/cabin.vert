layout(location = 0) in vec3 place;
layout(location = 1) in vec4 face;
layout(location = 2) in vec2 spot;
layout(location = 3) in vec4 tint;
layout(location = 4) in uvec4 trait;

uniform vec2 viewport;
uniform vec2 rearCentre;
uniform float cabinFocal;
uniform mat3 basis;
#ifdef CABIN_DEPTH
uniform bool fromSun;
#else
out vec3 sunshine;
#endif
uniform float handwheel;
uniform vec4 gaze;
uniform vec3 motion;
uniform float breath;
uniform vec4 grips;
uniform vec4 gears; // previous and next gate (R is zero), throw fraction, reach
uniform bool columnShift;
uniform vec2 cluster; // seat side, limiter rpm
uniform bool steering;
uniform bool inPanel;
uniform bool interior;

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
    mat2 turn = rotation(handwheel);
    vec2 lever = travel(gears.xyz,columnShift,cluster.x);
    vec3 hub = vec3(236.0,-12.0,lever.x);
    if (trait.z == 18u) {
      if (columnShift) {
        gl_Position = vec4(2.0,2.0,2.0,1.0);
        return;
      }
      vec3 joint = vec3(-317.0*cluster.x,-444.0,-65.0);
      vec3 knob = floor_knob(-cluster.x,lever);
      knob.yz = rotation(column_rake)*knob.yz;
      move_stick(p,n,knob-joint,247.0,trait.w);
      p += joint;
      p.yz = rotation(-column_rake)*p.yz;
      n.yz = rotation(-column_rake)*n.yz;
    } else if (trait.z == 17u) {
      parking_lever(p,n,cluster.x,trait.w == 255u,pedals.y,columnShift);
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
      steer_arm(p,n,trait.zw,spot.y,turn,cluster.x,columnShift,gears,grips,lever,pedals.xy,
                shoulder_load(motion.xy,breath),gaze.xz);
    } else {
      p.xy = turn * p.xy;
      n.xy = turn * n.xy;
    }
    p.yz = rotation(column_rake) * p.yz;
    n.yz = rotation(column_rake) * n.yz;
    p += vec3(68.0 * cluster.x, -265.0, 532.0);
  }
  if (inPanel && !mount_panel(p,n,columnShift)) {
    gl_Position = vec4(2.0,2.0,2.0,1.0);
    return;
  }
  // The door linings, dash and carpet share the shell's coordinates
  // in metres. Only the legs and pedals move with the driving seat.
  if (interior) {
    if (trait.z >= 35u && trait.z <= 38u) {
      footwell(p,n,trait.zw,shoes,pedals,columnShift);
      p.x -= 0.317*cluster.x;
    }
    p *= 1000.0;
  } else {
    // The instruments and column are in mm, +x to the driver's right.
    // Reflect the mount for a left-hand drive car, keeping the lettering.
    if (!steering) {
      p.x *= cluster.x;
      n.x *= cluster.x;
    }
    p += panel_offset * vec3(cluster.x,1.0,1.0);
    p.x = -p.x;
    n.x = -n.x;
  }
  // Project everything from the same moving eye as the road and rain.
  mat3 body = chassis_frame();
  vec3 fromEye = transpose(body) * (cars[0].xyz-eye.xyz) * 1000.0;
  mat3 toView = transpose(basis) * body;
  vec3 forward = vec3(1.0,1.0,-1.0);
  p = (toView * (fromEye + p)) * forward;
  n = (toView * n) * forward;
  local = interior ? place*1000.0 : place;
  // Curved acrylic covers are spherical caps of the same curvature
  // in dial space. Keep the centre fixed when mirroring the binnacle.
  if (trait.z == 4u && trait.w == 255u) local.xy = face.xy * vec2(cluster.x,1.0) / 0.15;
  colour = tint.rgb * tint.rgb;
  skin = spot;
  if (cluster.x < 0.0 && (trait.z == 4u || trait.z == 5u)) skin.x = 1.0 - skin.x;
  made = trait;
  if (interior && trait.z == 17u) made.z = 1u;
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
  vec2 projected = p.xy * cabinFocal;
  // Classify the complete assembly in panel coordinates. Both the
  // roof clip and the lower lip must follow the same projection.
  // The door mirror is on the other side of the panel origin.
  if (!interior && !inPanel && !steering && trait.z >= 14u && place.x < 0.0) {
    float scale = min(viewport.y / 720.0, viewport.x / 1050.0);
    float extra = max(0.0,viewport.y - 720.0*scale);
    float narrow = 1.0 - smoothstep(0.46,1.11,viewport.x/viewport.y);
    // The true position above is used for the optical path and for
    // lighting. On a single display keep the high mirror in the upper
    // field of view, including the cars with a very short windscreen.
    // Move the whole bracket rigidly in cabin space for projection.
    // The short 601 swivel needs 18 mm more lift to keep its roof
    // fixing above the picture even in the open cockpit view.
    vec2 mount = vec2(columnShift ? 234.0 : 216.0,594.0);
    vec3 travel = vec3(-66.0 * cluster.x, mount - rearCentre);
    p += (toView * travel) * forward;
    projected = p.xy * min(cabinFocal,scale*590.0);
    projected.y += (0.5*extra + narrow*scale*70.0)*p.z;
  }
  gl_Position = vec4(projected * 2.0 / viewport, p.z - 400.0, p.z);
}
