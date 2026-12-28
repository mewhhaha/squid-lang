// Shared by cabin.vert and the drivers in solid.vert. The origin is at
// the steering shaft. +x points right, +z forward, distances are in mm.

// Tip the top of the instrument faces away from the driver. The
// co-driver unit also turns inward on its mounting bracket.
bool mount_panel(inout vec3 p, inout vec3 n, bool columnShift) {
  if (columnShift && p.x < -120.0 && p.x > -196.0) {
    // The switch bank makes way for the shifter on a 601.
    return false;
  }
  if (p.x < -202.0) {
    // The column shift needs room through neutral and past first.
    // The 601 mounts a compact trip computer higher on its bracket
    // and puts the six switches in two rows on the passenger side.
    if (columnShift && p.y < -320.0) {
      float key = round((p.x+468.0)/44.0);
      p.x += 6.0-132.0*floor(key/3.0);
      p.y -= 44.0*floor(key/3.0);
    }
    mat2 aim = rotation(trip_tilt(columnShift));
    p.xz = trip_pivot + aim * (p.xz - trip_pivot);
    n.xz = aim * n.xz;
    if (columnShift) p = small_trip + (p-trip_centre)*small_scale;
  }
  p.yz = panel_pivot + rotation(panel_tilt) * (p.yz - panel_pivot);
  n.yz = rotation(panel_tilt) * n.yz;
  return true;
}

void bend_joint(inout vec3 p, inout vec3 n, vec2 pivot, float amount) {
  mat2 r = rotation(-amount);
  p.xz = pivot + r*(p.xz-pivot);
  n.xz = r*n.xz;
}

// Work in the same frame at each grip as driver.fingers. Start at the
// last joint so each segment inherits the bends closer to the palm.
void open_finger(inout vec3 p, inout vec3 n, float side, float spread, float j, float row) {
  mat2 localGrip = mat2(0.93969*side,-0.34202*side,0.34202,0.93969);
  p.xy = localGrip*p.xy;
  n.xy = localGrip*n.xy;
  bend_joint(p,n,vec2(-8.88+2.4*j,24.44+0.3*j),0.74*spread*smoothstep(0.66,0.85,row));
  bend_joint(p,n,vec2(23.4+j,19.5-1.42*j),0.91*spread*smoothstep(0.42,0.61,row));
  bend_joint(p,n,vec2(30.9-0.76*j,-15.0-1.12*j),0.38*spread*smoothstep(0.16,0.34,row));
  p.xy = transpose(localGrip)*p.xy;
  n.xy = transpose(localGrip)*n.xy;
}

// Rotate between two unit directions without choosing a roll angle.
vec3 aim_arm(vec3 a, vec3 b, vec3 v) {
  vec3 axis = cross(a,b);
  return v + cross(axis,v + cross(axis,v) / max(0.001,1.0+dot(a,b)));
}

// The belts take the lateral and braking load. The backrest limits
// travel under acceleration. Displacements are in millimetres, relative
// to the seat with +x to the left.
vec3 shoulder_load(vec2 acceleration, float rise) {
  float side = clamp(-0.88*acceleration.x,-9.6,9.6);
  float surge = clamp(-1.04*acceleration.y,-4.0,12.0);
  return vec3(side,2.4*rise - 0.21*surge,surge + 1.7*rise);
}

// Follow only a little of the head turn. The two shoulders rotate about
// the spine and one shoulder advances as the driver looks into a turn.
vec3 upper_back(vec3 load, vec2 glance, float lateral) {
  return load + vec3(0,lateral*glance.y*0.25,-lateral*glance.x*0.068);
}

vec3 shoulder_at(float side, vec3 load, vec2 glance) {
  vec3 displacement = upper_back(load,glance,-side*190.0);
  vec3 rest = vec3(side*190.0,-29.0,-512.0);
  // From car space to the coordinates of the raked steering wheel.
  return rest + vec3(-displacement.x,rotation(-0.26)*displacement.yz);
}

// Intersection of the spheres reached by the upper and lower arms.
// The elbow tracks downwards and outwards about the line of reach.
vec3 elbow_at(vec3 wrist, vec3 shoulder, float side, vec3 neutral, float align, float spread) {
  vec3 reach = shoulder - wrist;
  float span = length(reach);
  vec3 axis = reach/span;
  vec3 pole = vec3(side*spread,-1.0,-0.23);
  vec3 down = normalize(pole-axis*dot(pole,axis));
  // Share the turn between wrist and shoulder without allowing the
  // elbow to swing through the chest or rise through the door glass.
  vec3 target = neutral-axis*dot(neutral,axis);
  down = normalize(mix(down,target/max(length(target),0.15),align));
  const float arm = 317.0;
  const float forearm = 307.0;
  float at = (span*span + forearm*forearm - arm*arm) / (2.0*span);
  return wrist + axis*at + down*sqrt(max(0.0,forearm*forearm-at*at));
}

// Conform to the elliptical grip under this hand as the leather
// slides past. At a spoke, leave room for the web on the inside
// of the rim, fingers behind it and the thumb in front.
vec3 on_rim(vec3 p, mat2 turn, bool finger, bool thumb, float change) {
  vec2 q = transpose(turn)*p.xy;
  float r = length(q);
  if (change>=1.0 || r<80.0 || r>235.0 || abs(p.z)>46.0) return p;
  float swell = 1.0-smoothstep(0.04,0.26,abs(q.y/r-0.3));
  float width = 18.5+5.0*swell;
  float center = 175.0-3.0*swell;
  vec2 radial = vec2((r-center)/width,p.z/21.0);
  float scale = max(1.0,0.980/max(0.1,length(radial)));
  vec3 fitted = vec3(p.xy*(center+radial.x*scale*width)/r,p.z*scale);
  if (finger) {
    float web = 1.0-smoothstep(149.0,170.0,length(fitted.xy));
    if (thumb) fitted.z = mix(fitted.z,min(fitted.z,-15.0),web);
    else fitted.z = mix(fitted.z,max(fitted.z,19.5),web);
  }
  return mix(fitted,p,change);
}

vec3 floor_knob(float side, vec2 lever) {
  return vec3(side*359.0+lever.x,-192.0,-28.0+lever.y);
}

// A rigid knob rocks with the shaft. Each pleat slides laterally by
// the shaft offset at that height. Correct the normals for this shear.
// Use the same throw in millimetres (cabin) and metres (outside).
void move_stick(inout vec3 p, inout vec3 n, vec3 shaft, float height, uint section) {
  if (section == 128u) {
    vec2 tilt = shaft.xz / shaft.y;
    p.xz += tilt*max(0.0,p.y);
    if (p.y > 0.0) n = normalize(vec3(n.x,n.y-dot(n.xz,tilt),n.z));
    return;
  }
  vec3 up = vec3(0,1,0);
  vec3 axis = normalize(shaft);
  if (section == 255u) p.y += length(shaft)-height;
  else p.y *= length(shaft)/height;
  p = aim_arm(up,axis,p);
  n = aim_arm(up,axis,n);
}

// x transfers the hand between levers, y pulls the handbrake.
// z and w are accelerator and service brake travel.
uniform vec4 pedals;

// The column change passes over the handbrake. Tip the 601's
// fly-off lever forward on its bracket to clear the moving forearm.
float handle_pitch(float pull, bool columnShift) {
  return mix(0.67,0.43,pull)-0.26+(columnShift ? 0.08 : 0.0);
}
vec3 handle_pivot(float side) {
  return vec3(246.0*side,rotation(-0.26)*vec2(-451.0,-350.0));
}

void parking_lever(inout vec3 p, inout vec3 n, float seat, bool moves, float pull, bool columnShift) {
  mat2 pitch = rotation(moves ? handle_pitch(pull,columnShift) : -0.26);
  p.yz = pitch * p.yz;
  n.yz = pitch * n.yz;
  p += handle_pivot(-seat);
}

void steer_arm(inout vec3 p, inout vec3 n, uvec2 part, float row, mat2 turn,
               float seat, bool columnShift, vec4 gears, vec4 grips, vec2 lever, vec2 brakeHand,
               vec3 load, vec2 glance) {
  vec3 hub = vec3(236.0,-12.0,lever.x);
  bool upper = part.x == 14u;
  bool sleeve = part.x == 9u || upper;
  float side = sleeve ? (part.y > 0u ? 1.0 : -1.0) : sign(p.x);
  float extension = side * seat < 0.0 ? gears.w : 0.0;
  float crossGate = extension>0.0 ? brakeHand.x : 0.0;
  // Open the fingers before the wrist departs either handle.
  float release = smoothstep(0.0,0.076,min(crossGate,1.0-crossGate));
  float brake = smoothstep(0.057,0.943,crossGate);
  Reach reach = reach_for(extension,columnShift);
  if (brake>0.0) {
    Reach lower = reach_for(extension,false);
    reach.across = mix(reach.across,lower.across,brake);
    reach.forward = mix(reach.forward,lower.forward,brake);
    reach.lift = mix(reach.lift,lower.lift,brake);
    reach.spread = mix(reach.spread,lower.spread,brake);
  }
  float take = reach.across;
  // Let go, lift clear of the rim, then reach for the knob.
  vec3 grip = vec3(side*161.63,58.83,0.0);
  vec3 knob = columnShift ? hub + vec3(rotation(lever.y)*vec2(92.43,-4.61),1.57)
                          : floor_knob(side,lever);
  vec3 handle = handle_pivot(side) + vec3(0,rotation(handle_pitch(brakeHand.y,columnShift))*vec2(296.0,0));
  vec3 target = mix(knob,handle,brake);
  float transfer = 4.0*brake*(1.0-brake)*take;
  // A transfer starts with the same small lift off the knob as a
  // return to the wheel. Do this before swinging across the tunnel.
  float spread = max(reach.spread,release*take);
  reach.lift += (columnShift ? 4.0 : 6.8) * (spread*spread - reach.spread*reach.spread) * (1.0-brake);
  reach.spread = spread;
  Hold hold = hand_angle(grips,side);
  mat2 wind = rotation(hold.angle);
  // A guiding hand cups the rim lightly. Keep the outside hand
  // closed when the other hand is moving the selector.
  float feed = hold.feed*(1.0-smoothstep(0.0,0.28,gears.w));
  reach.spread = max(reach.spread,0.41*feed);
  vec2 raised = grip.xy + vec2(side*8.0,2.91)*reach.spread*reach.spread;
  vec3 contact = vec3(mix(wind*raised,target.xy,take),target.z*reach.forward-reach.lift-6.0*feed);
  // A low steering grip brings the little finger behind the rim as
  // the palm comes free. Leave space before reaching for the column.
  if (columnShift) {
    float low = smoothstep(0.70,0.90,-side*hold.angle);
    contact.z -= 10.0*low*smoothstep(0.14,0.30,extension)*(1.0-smoothstep(0.31,0.55,extension));
  }
  // Come round the back of the upright post. A downshift on release
  // goes directly to the other lever, clearing the tops of both grips.
  contact.z += handle.z*brake*smoothstep(0.10,0.46,extension)*(1.0-reach.forward);
  vec3 over = vec3(side*63.0,129.0,-87.0);
  // A low gate can sit beside the fingers even once the palm
  // is over the post. Withdraw into the space behind both levers.
  if (!columnShift) over += vec3(-side*92.0,0.0,-133.0)*smoothstep(0.39,0.83,brake);
  contact += over*transfer;
  mat3 palm = mat3(wind);
  if (take > 0.0) {
    // Give the thumb room past the upright brake on the way down.
    float clearPost = columnShift ? 0.0 : 90.0*smoothstep(0.52,0.87,take)*(1.0-brake);
    // The left-hand lockout brings the returning thumb closer to
    // the brake handle. Swing a little wider as it passes the top.
    clearPost += 4.7*max(0.0,-39.0-lever.x)*(1.0-brake);
    contact.x += side*(288.0+clearPost)*take*(1.0-take);
    // From a low hold, arc over the knob on the way to second or fourth.
    contact.yz += vec2(210.0,-96.0)*take*(1.0-take)*(columnShift ? brake : 1.0);
    // Cup the ball from above and roll the forearm across the
    // tunnel. In the wheel frame each lane is 39 mm apart and
    // the throw travels 40 mm either side of the centre at +2.
    // The column shift and handbrake have cylindrical grips.
    float lane = side * lever.x / 39.0;
    float throwZ = (lever.y-2.0) / 40.0;
    float bank = columnShift ? lever.y-1.663 : side*(0.872-0.095*lane+0.01*throwZ);
    float rock = columnShift ? 0.0 : -0.32+0.10*lane+0.06*throwZ;
    float roll = mix(hold.angle,mix(bank,-side*0.349,brake),take);
    mat2 pitch = rotation(mix(rock,handle_pitch(brakeHand.y,columnShift),brake)*take);
    palm = mat3(1,0,0, 0,pitch[0], 0,pitch[1])*mat3(rotation(roll));
    if (!columnShift) {
      mat2 swing = rotation(-side*(0.77+0.075*lane)*(1.0-brake)*take);
      palm = mat3(swing[0].x,0,swing[0].y, 0,1,0, swing[1].x,0,swing[1].y)*palm;
    }
    contact += palm*vec3(side*8.0,2.91,0.0)*reach.spread*reach.spread*take;
  }

  // Steer the gauntlet from the base of the palm. The cuff and
  // forearm stay on one line even when changing to opposite lock.
  // Roll the palm about the tangent to the grip as the arm rises.
  // This retains contact without hinging the wrist sideways.
  float follow = 1.0-smoothstep(0.0,0.40,extension);
  // Tuck the outside elbow under the window as the hand rises.
  // The door is closer in the 601. Roll the palm around the tangent
  // so the adjustment comes from the shoulder and not the wrist.
  bool outsideArm = side * seat > 0.0;
  float raisedHand = smoothstep(-0.79,-0.07,side*hold.angle);
  float room = 0.42-(columnShift ? 0.16 : 0.10)*raisedHand;
  float resting = outsideArm ? 0.29 : 0.04;
  float curl = side*clamp(-0.54*(side*hold.angle+resting),-0.19,0.158)*follow;
  // The door-side hand carries a longer stroke with the other hand
  // on a lever. Roll around the leather as it approaches the top.
  if (outsideArm) {
    curl -= side*0.31*smoothstep(0.0,0.54,side*hold.angle);
    room = mix(room,0.435,smoothstep(0.16,0.44,side*hold.angle));
  }
  mat2 twist = rotation(curl);
  mat3 hinge = mat3(rotation(0.34906585*side));
  palm = palm * hinge * mat3(twist[0].x,0,twist[0].y, 0,1,0, twist[1].x,0,twist[1].y) * transpose(hinge);
  vec3 original = contact + palm * vec3(vec2(side*234.35,-9.41)-grip.xy, -103.0);
  vec3 outward = normalize(palm*vec3(side*0.40994,-0.51026,-0.75603));
  vec3 joint = original - outward*63.0;
  // The inboard elbow can follow the wrist higher, above the tunnel.
  // Leave the other elbow low as the hand rises alongside the door.
  float tuck = (outsideArm ? mix(0.52,0.27,raisedHand) : 0.49)*follow;
  if (columnShift) {
    // Fold the elbow in toward the ribs to reach first and third.
    // The stalk lifts the palm away from the stem for second and fourth.
    float toward = mix(0.72,0.45,smoothstep(0.15,1.22,lever.y));
    tuck += toward*smoothstep(0.30,0.60,extension)*(1.0-brake);
  }
  vec3 shoulder = shoulder_at(side,load,glance);
  vec3 elbow = elbow_at(joint,shoulder,side,outward,tuck,outsideArm ? room : 0.52);
  vec3 axis = normalize(elbow-joint);
  // While the grip is open, let the palm follow the forearm.
  // Keep the centre of contact on the arc above the levers.
  float loose = 0.68*smoothstep(0.08,0.36,extension)*(1.0-smoothstep(0.53,0.76,extension));
  loose = max(loose,0.61*transfer);
  if (loose > 0.0) {
    vec3 guide = normalize(mix(outward,axis,loose));
    palm = mat3(aim_arm(outward,guide,palm[0]),
                aim_arm(outward,guide,palm[1]),
                aim_arm(outward,guide,palm[2]));
    joint = contact + aim_arm(outward,guide,joint-contact);
    outward = guide;
    elbow = elbow_at(joint,shoulder,side,outward,tuck,0.52);
    axis = normalize(elbow-joint);
  }
  if (sleeve) {
    vec3 cuffX = aim_arm(outward,axis,palm*vec3(side*0.77958,0.62630,0.0));
    vec3 cuffY = cross(cuffX,axis)*side;
    float t = upper ? 1.0 : p.z;
    vec3 center = mix(joint + axis*63.0, elbow, t);
    // Rotate the seam progressively between cuff and elbow.
    vec3 across = normalize(cross(axis,vec3(0,1,0))) * side;
    float twistBack = atan(dot(across,cuffY),dot(across,cuffX))*smoothstep(0.0,1.0,t);
    vec3 dx = cos(twistBack)*cuffX + sin(twistBack)*cuffY;
    vec3 dy = cross(dx,axis)*side;
    vec3 roundArm = p.x*dx + p.y*dy;
    vec3 fabric = n.x*dx + n.y*dy;
    float distance = upper ? p.z*317.0 : (1.0-p.z)*244.0;
    if (upper || distance < 238.0) {
      // The seam bends around the outside of the elbow and gathers
      // along the inside. Work in the plane containing the three joints.
      vec3 arm = normalize(shoulder-elbow);
      float sideOfElbow = upper ? 1.0 : -1.0;
      vec3 ahead = normalize(arm+axis);
      vec3 into = dot(arm,axis) < 0.99999 ? normalize(arm-axis) : dy;
      float c = clamp(dot(arm,ahead),0.01,1.0);
      float s = max(dot(arm,into),0.0);
      vec3 inside = ahead*s + into*c;
      // Preserve the component along the hinge. Offset each longitudinal
      // seam according to its position on the sleeve.
      float v = dot(roundArm,inside);
      float amount = dot(fabric,inside);
      float positive = 0.5*(v+sqrt(v*v+20.0));
      float radial = v-positive*(1.0-sqrt(c))*(1.0-smoothstep(119.0,238.0,distance));
      float span = 116.0+94.0*smoothstep(-48.0,54.0,v);
      vec3 line = upper ? arm : axis;
      vec3 bend = into*c - ahead*(sideOfElbow*s);
      vec3 point = line*(distance*sideOfElbow)+bend*radial;
      if (distance < span) {
        // Quadratic arc through the joint with a continuous tangent
        // where the two halves of the sleeve meet.
        float crown = (positive-v)+63.0*smoothstep(-76.0,38.0,v);
        float handle = min((c*span-s*radial)*0.82,c*2.7 + crown*s/(1.0+c));
        float start = (radial+s*handle)/c;
        vec2 end = vec2(c*span-s*radial,s*span+c*radial);
        float u = distance/span;
        u += 0.55*u*(1.0-u);
        vec2 h = vec2(handle,start);
        vec2 m = mix(vec2(0,start),h,u);
        vec2 k = mix(h,end,u);
        vec2 f = mix(m,k,u);
        point = ahead*(sideOfElbow*f.x)+into*f.y;
        vec2 tangent = normalize(k-m);
        line = ahead*tangent.x + into*(sideOfElbow*tangent.y);
        bend = into*tangent.x - ahead*(sideOfElbow*tangent.y);
      }
      p = elbow + point + (roundArm-inside*v);
      n = normalize(fabric-inside*amount + bend*amount + line*n.z);
    } else {
      p = center + roundArm;
      n = normalize(fabric + axis * n.z);
    }
  } else {
    vec3 delta = p - grip;
    if (part.x == 10u) {
      if (part.y == 255u) {
        // Clear the inner lip, then close a little tighter around
        // the 601's narrower handle.
        float lift = reach.spread - (columnShift ? 0.0577*take*(1.0-brake) : 0.0);
        delta += vec3(-30.0*side,3.0,-9.0) * lift * smoothstep(0.27,0.73,row);
      } else if (reach.spread > 0.0) {
        open_finger(delta,n,side,reach.spread,float(part.y),row);
      }
    }
    p = palm * delta + contact;
    n = palm * n;
    bool thumb = part.x==10u && part.y==255u;
    if (part.x != 10u || thumb) {
      float section = thumb ? 3.2+15.0*row :
                  part.x==12u ? 0.25+3.5*row :
                  part.x==13u ? 0.8+2.4*row : 15.0*row;
      float amount = 1.0-smoothstep(1.0,7.5,section);
      vec3 bend = normalize(mix(outward,axis,amount));
      p = joint+aim_arm(outward,bend,p-joint);
      n = aim_arm(outward,bend,n);
    }
    p = on_rim(p,turn,part.x==10u,thumb,smoothstep(0.0,0.65,take));
  }
}

uniform vec2 shoes; // left clutch travel and movement across to the brake

// Work in the hinged pedal frame, with the driving shoe resting flat
// against the pad. Lift the toe clear while crossing between pedals.
void footwell(inout vec3 p, inout vec3 n, uvec2 part, vec2 shoes, vec4 pedals, bool columnShift) {
  float across = shoes.y;
  // The 601 has a shallow pedal box behind its front wheelhouses.
  float setback = columnShift ? 0.061 : 0.0;
  if (part.x == 35u) {
    // Let the lower trouser leg follow the ankle from the knee down.
    float ankle = smoothstep(0.255,0.493,p.z);
    if (p.x < 0.0) p.x += 0.097 * across * ankle;
    p.z -= setback * ankle;
    return;
  }
  bool lever = part.x == 38u;
  bool left = lever ? part.y == 255u : part.x == 36u;
  bool brake = lever ? part.y == 128u : across > 0.5;
  float press = left ? shoes.x : (brake ? pedals.w : pedals.z);
  float sweep = left ? 0.38 : lever ? (brake ? 0.22 : 0.30) : mix(0.30,0.22,across);
  float pitch = 1.075 - sweep * press;
  if (!lever) {
    p.x += left ? 0.106 : mix(-0.097,0.0,across);
    if (!left) pitch += 0.50 * across * (1.0-across);
  }
  mat2 hinge = rotation(-pitch);
  p.yz = hinge * p.yz + vec2(0.2544,0.545-setback);
  if (part.x == 37u) p.y += 0.004*across*(1.0-across);
  n.yz = hinge * n.yz;
}
