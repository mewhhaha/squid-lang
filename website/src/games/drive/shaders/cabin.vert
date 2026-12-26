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
uniform vec3 motion;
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

mat2 rotation(float a) { return mat2(cos(a), sin(a), -sin(a), cos(a)); }

void bend_joint(inout vec3 p, inout vec3 n, vec2 pivot, float amount) {
  mat2 r = rotation(-amount);
  p.xz = pivot + r*(p.xz-pivot);
  n.xz = r*n.xz;
}

// Work in the same frame at each grip as driver.fingers. Start at the
// last joint so each segment inherits the bends closer to the palm.
void open_finger(inout vec3 p, inout vec3 n, float side, float spread) {
  mat2 localGrip = mat2(0.93969*side,-0.34202*side,0.34202,0.93969);
  p.xy = localGrip*p.xy;
  n.xy = localGrip*n.xy;
  float j = float(trait.w);
  bend_joint(p,n,vec2(-8.88+2.4*j,24.44+0.3*j),0.74*spread*smoothstep(0.66,0.85,spot.y));
  bend_joint(p,n,vec2(23.4+j,19.5-1.42*j),0.91*spread*smoothstep(0.42,0.61,spot.y));
  bend_joint(p,n,vec2(30.9-0.76*j,-15.0-1.12*j),0.38*spread*smoothstep(0.16,0.34,spot.y));
  p.xy = transpose(localGrip)*p.xy;
  n.xy = transpose(localGrip)*n.xy;
}

void main() {
  vec3 p = place;
  vec3 n = face.xyz;
  if (steering) {
    // Compress the last part of the virtual rack so both hands can stay
    // on the rim while the front wheels use their full range of lock.
    float angle = 1.37 * atan(driver.y * 8.3);
    mat2 turn = rotation(angle);
    vec2 lever = travel(gears.xyz,columnShift);
    vec3 hub = vec3(236.0,-12.0,lever.x);
    if (trait.z == 11u) {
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
      bool sleeve = trait.z == 9u;
      float side = sleeve ? (trait.w > 0u ? 1.0 : -1.0) : sign(place.x);
      Reach reach = reach_for(side * cluster.x < 0.0 ? gears.w : 0.0,columnShift);
      float take = reach.across;
      // Let go, lift clear of the rim, then reach for the knob. The
      // floor-mounted levers are between the seats below the sightline.
      vec3 grip = vec3(side*161.63,58.83,0.0);
      vec3 knob = columnShift ? hub + vec3(rotation(lever.y)*vec2(92.43,-4.61),1.57)
                              : vec3(side*359.0 + lever.x,-192.0,-28.0+lever.y);
      vec2 raised = grip.xy + vec2(side*8.0,2.91)*reach.spread*reach.spread;
      vec3 contact = vec3(mix(turn*raised,knob.xy,take),knob.z*reach.forward-reach.lift);
      contact.x += side*288.0*take*(1.0-take);
      float roll = mix(angle,columnShift ? lever.y-1.663 : side*0.52,take);
      mat2 twist = rotation(roll);
      // The wrist turns with the column lever. Lift away from the handle
      // along the hand's local radius just as on the wheel.
      if (columnShift) contact.xy += twist*vec2(8.0,2.91)*reach.spread*reach.spread*take;
      if (sleeve) {
        // Position and section axes of the last ring of the glove
        // in driver.sq, with the same rotation as the shifting hand.
        vec3 wrist = contact + vec3(twist * (vec2(side*234.35,-9.41)-grip.xy), -103.0);
        vec3 cuffX = vec3(twist * vec2(side*0.77958,0.62630),0.0);
        vec3 cuffY = vec3(twist * vec2(-side*0.47350,0.58938),-0.65454);
        vec3 outwards = vec3(twist * vec2(side*0.40994,-0.51026),-0.75603);
        vec3 elbow = vec3(side*(268.0+take*45.0), -228.0-take*40.0, -310.0);
        float t = place.z;
        vec3 bend = vec3(24.0*side, 12.0, -104.0);
        vec3 center = mix(wrist, elbow, t) + bend * (t * (1.0-t));
        vec3 axis = normalize(elbow - wrist + bend * (1.0 - 2.0*t));
        vec3 across = normalize(cross(axis,vec3(0,1,0))) * side;
        vec3 forward = cross(across, axis) * side;
        float turn = (roll*side*0.72+0.46)*(1.0-t);
        float join = smoothstep(0.0,0.19,t);
        center = mix(wrist + outwards*t*340.0, center, join);
        vec3 dx = normalize(mix(cuffX,cos(turn)*across+sin(turn)*forward,join));
        vec3 dy = mix(cuffY,cos(turn)*forward-sin(turn)*across,join);
        dy = normalize(dy - dx*dot(dx,dy));
        p = center + place.x * dx + place.y * dy;
        n = normalize(dx * n.x + dy * n.y + mix(outwards,axis,join) * n.z);
      } else {
        vec3 delta = p - grip;
        if (trait.z == 10u) {
          if (trait.w == 255u) {
            // Clear the inner lip, then close a little tighter around
            // the 601's narrower handle.
            float lift = reach.spread - (columnShift ? 0.0577*take : 0.0);
            delta += vec3(-30.0*side,3.0,-9.0) * lift * smoothstep(0.27,0.73,spot.y);
          } else if (reach.spread > 0.0) {
            open_finger(delta,n,side,reach.spread);
          }
        }
        p = vec3(twist * delta.xy,delta.z) + contact;
        n.xy = twist * n.xy;
      }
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
