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

// Rotate between two unit directions without choosing a roll angle.
vec3 aim_arm(vec3 a, vec3 b, vec3 v) {
  vec3 axis = cross(a,b);
  return v + cross(axis,v + cross(axis,v) / max(0.001,1.0+dot(a,b)));
}

// Intersection of the spheres reached by the upper and lower arms.
// The elbow tracks downwards and outwards about the line of reach.
vec3 elbow_at(vec3 wrist, float side) {
  vec3 shoulder = vec3(side*190.0,-29.0,-512.0);
  vec3 reach = shoulder - wrist;
  float span = length(reach);
  vec3 axis = reach/span;
  vec3 pole = vec3(side*0.52,-1.0,-0.23);
  vec3 down = normalize(pole-axis*dot(pole,axis));
  const float arm = 317.0;
  const float forearm = 307.0;
  float at = (span*span + forearm*forearm - arm*arm) / (2.0*span);
  return wrist + axis*at + down*sqrt(max(0.0,forearm*forearm-at*at));
}

// Conform to the elliptical grip under this hand as the leather
// slides past. At a spoke, leave room for the web on the inside
// of the rim, fingers behind it and the thumb in front.
vec3 on_rim(vec3 p, mat2 turn, bool thumb, float change) {
  vec2 q = transpose(turn)*p.xy;
  float r = length(q);
  if (change>=1.0 || r<80.0 || r>235.0 || abs(p.z)>46.0) return p;
  float swell = 1.0-smoothstep(0.04,0.26,abs(q.y/r-0.3));
  float width = 18.5+5.0*swell;
  float center = 175.0-3.0*swell;
  vec2 radial = vec2((r-center)/width,p.z/21.0);
  float scale = max(1.0,0.980/max(0.1,length(radial)));
  vec3 fitted = vec3(p.xy*(center+radial.x*scale*width)/r,p.z*scale);
  if (trait.z==10u) {
    float web = 1.0-smoothstep(149.0,170.0,length(fitted.xy));
    if (thumb) fitted.z = mix(fitted.z,min(fitted.z,-15.0),web);
    else fitted.z = mix(fitted.z,max(fitted.z,19.5),web);
  }
  return mix(fitted,p,change);
}

void main() {
  vec3 p = place;
  vec3 n = face.xyz;
  if (steering) {
    float angle = rack(driver.y);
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
      Hold hold = hand_angle(grips,side);
      mat2 wind = rotation(hold.angle);
      // A guiding hand cups the rim lightly. Keep the outside hand
      // closed when the other hand is moving the selector.
      float feed = hold.feed*(1.0-smoothstep(0.0,0.28,gears.w));
      reach.spread = max(reach.spread,0.41*feed);
      vec2 raised = grip.xy + vec2(side*8.0,2.91)*reach.spread*reach.spread;
      vec3 contact = vec3(mix(wind*raised,knob.xy,take),knob.z*reach.forward-reach.lift-6.0*feed);
      contact.x += side*288.0*take*(1.0-take);
      float roll = mix(hold.angle,columnShift ? lever.y-1.663 : side*0.52,take);
      mat2 twist = rotation(roll);
      if (columnShift) contact.xy += twist*vec2(8.0,2.91)*reach.spread*reach.spread*take;

      // Steer the gauntlet from the base of the palm. The cuff and
      // forearm stay on one line even when changing to opposite lock.
      vec3 original = contact + vec3(twist * (vec2(side*234.35,-9.41)-grip.xy), -103.0);
      vec3 outward = normalize(vec3(twist*vec2(side*0.40994,-0.51026),-0.75603));
      vec3 joint = original - outward*63.0;
      vec3 elbow = elbow_at(joint,side);
      vec3 axis = normalize(elbow-joint);
      if (sleeve) {
        vec3 cuffX = aim_arm(outward,axis,vec3(twist*vec2(side*0.77958,0.62630),0.0));
        vec3 cuffY = cross(cuffX,axis)*side;
        float t = place.z;
        vec3 center = mix(joint + axis*63.0, elbow, t);
        // Rotate the seam progressively between cuff and elbow.
        vec3 across = normalize(cross(axis,vec3(0,1,0))) * side;
        float twistBack = atan(dot(across,cuffY),dot(across,cuffX))*smoothstep(0.0,1.0,t);
        vec3 dx = cos(twistBack)*cuffX + sin(twistBack)*cuffY;
        vec3 dy = cross(dx,axis)*side;
        p = center + place.x * dx + place.y * dy;
        n = normalize(dx * n.x + dy * n.y + axis * n.z);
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
        bool thumb = trait.z==10u && trait.w==255u;
        if (trait.z != 10u || thumb) {
          float row = thumb ? 3.2+15.0*spot.y :
                      trait.z==12u ? 0.25+3.5*spot.y :
                      trait.z==13u ? 0.8+2.4*spot.y : 15.0*spot.y;
          float amount = 1.0-smoothstep(1.0,7.5,row);
          vec3 bend = normalize(mix(outward,axis,amount));
          p = joint+aim_arm(outward,bend,p-joint);
          n = aim_arm(outward,bend,n);
        }
        p = on_rim(p,turn,thumb,smoothstep(0.0,0.65,take));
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
