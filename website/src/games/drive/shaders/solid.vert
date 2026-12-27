layout(location = 0) in vec3 place;
layout(location = 1) in vec4 face;
layout(location = 2) in vec2 spot;
layout(location = 3) in vec4 tint;
layout(location = 4) in uvec4 trait;
// Trees and grass stand here in their thousands.
layout(location = 5) in vec4 stand;

#ifdef CAPTURE
uniform float captureAngle;
uniform float captureForm;
#endif
uniform vec4 condition;
uniform vec4 gaze;
uniform bool wheelCentre;
uniform bool inPanel;
uniform vec4 grips;
uniform vec4 gears;
uniform vec4 sweep; // current and previous blade angle, phase, distance
uniform vec4 hatch;
uniform vec4 windscreen; // scuttle yz, uphill unit vector yz
uniform vec4 badge;
uniform mat4 model;
uniform mat4 model_before;
uniform mat4 view; // the shadow's or the mirror's own lens
uniform vec3 viewer; // whom flat trees turn to face

out vec3 at;
out vec3 local;
out vec3 facing;
out vec3 face_local;
out vec2 skin;
out vec4 colour;
flat out uvec4 made;
#if (!defined(OUTSIDE) && (defined(LEAF) || defined(FAR))) || (defined(SHADOW) && defined(LEAF))
flat out float crown;
#endif
out vec4 now;
out vec4 before;

#if defined(LEAF) || defined(FAR)
// A young tree still has limbs low on the trunk. As its neighbours
// crowd it, the lower branches wither, leaving a higher live crown.
float fir_form(float seed, float high) {
  float shade = fract(seed * 8.67) * smoothstep(5.5, 15.0, high);
  float tier = floor(shade * 3.0);
  return tier * 2.0 + step(0.5, fract(seed * 13.31));
}
#endif

vec3 sway(vec3 p, float high, float seed, float when) {
  float gust = sin(when * 1.3 + p.x * 0.05 + p.z * 0.04) * 0.5 + 0.5;
  float a = sin(when * (2.1 + seed) + p.x * 0.7 + seed * 40.0);
  return vec3(0.8, 0.0, 0.6) * (a * 0.6 + gust) * high;
}

#ifdef CAR
mat3 blade_frame(vec3 x, vec3 y, vec3 z, float angle) {
  float c = cos(angle), s = sin(angle);
  return mat3(c*x-s*y,s*x+c*y,z);
}
#endif

// The hand swings about the elbow. The ribbon is anchored at the
// stakes, so only its centre flutters. Include the preceding pose for
// motion blur and use this pose for depth, reflections and shadows.
vec3 gust(vec3 p, uint kind, vec2 joint, float t) {
  if (kind == 26u) {
    float a = 0.63 * sin(7.5*t + joint.x * 2.45 + joint.y);
    float h = max(0.0,p.y - joint.x);
    return h * vec3(sin(joint.y)*sin(a),cos(a)-1.0,cos(joint.y)*sin(a));
  }
  float loose = 4.0 * joint.x * (1.0-joint.x);
  float wave = 0.039 * loose * sin(6.7*t + p.x*1.53 - p.z*2.88);
  return vec3(1.0,0.58,0.29) * wave;
}

#if defined(CAR) || (defined(SHADOW) && !defined(STAND))
uniform vec4 flaps;
// The moving shell, its closed reflection mesh and the sun and lamp
// casters take the same set. All lengths are in the car's local frame.
uniform int folded; // 0 straight, 1 same as last frame, 2 fresh impact
uniform vec4 folds[8];
#ifdef CAR
uniform vec4 lastFolds[8];
#endif

// xyz is a spatial gradient, w the value of the field. Keeping the
// gradient lets a broad highlight bend across a dent without a seam.
vec4 taper(float u, vec3 slope) {
  float t = clamp(u,0.0,1.0);
  return vec4(slope*(6.0*t*(1.0-t)), t*t*(3.0-2.0*t));
}

vec4 times(vec4 a, vec4 b) {
  return vec4(a.xyz*b.w + b.xyz*a.w, a.w*b.w);
}

// Move a point along one axis. The inverse transpose for this rank-one
// change of basis is exact even when the fold is too deep for a tilt.
void press(inout vec3 p, inout vec3 n, vec3 axis, vec4 amount) {
  p += axis*amount.w;
  n -= amount.xyz*(dot(n,axis)/(1.0+dot(amount.xyz,axis)));
}

// A panel flattens near the strike, with a tighter crease along the
// actual height of the rail rib or the other car's bumper.
vec4 hollow(vec3 p, vec4 dent) {
  if (dent.w == 0.0) return vec4(0);
  vec2 slope = vec2(3.28,dent.z);
  vec2 d = (p.yz-dent.xy)*slope;
  float r = dot(d,d);
  if (r >= 1.0) return vec4(0);
  float a = 1.0-r;
  vec4 wall = vec4(0.0,-4.0*a*d*slope,a*a);
  float v = d.x*4.1;
  float lip = max(0.0,1.0-v*v);
  vec4 rib = vec4(0.0,-4.0*v*lip*4.1*slope.x,0.0,lip*lip);
  return dent.w*times(wall,vec4(0,0,0,0.82) + 0.18*rib);
}

void crumple(inout vec3 p, inout vec3 n, vec4 data[8]) {
  vec4 box = data[0]; // half width, half length, half wheelbase, tyre radius
  if (box.x == 0.0 || p.y > 1.02) return;
  vec3 flank = vec3(sign(p.x),0.0,0.0);
  vec3 end = vec3(0.0,0.0,sign(p.z));
  const vec3 up = vec3(0,1,0);
  float across = abs(p.x);
  float along = abs(p.z);

  if (across > box.x-0.18 && p.y < 0.77) {
    int index = p.x > 0.0 ? 2 : 5;
    vec4 door = hollow(p,data[index]);
    vec4 corner = hollow(p,data[index + (p.z > 0.0 ? 1 : 2)]);
    vec4 dent = door + corner - times(door,corner)*(1.0/0.049);
    if (dent.w > 0.0) {
      // Preserve the internal tub, window waist and swept wheel opening.
      vec4 skin = taper((across-box.x+0.18)/0.135,flank/0.135);
      vec4 top = taper((0.77-p.y)/0.115,-up/0.115);
      vec4 sill = taper((p.y-0.155)/0.125,up/0.125);
      vec2 rim = vec2(along-box.z,max(0.0,p.y-box.w));
      float dist = length(rim);
      vec3 outwards = (end*rim.x + up*rim.y)/max(0.001,dist);
      // Include the tallest high-profile liner and its rolled edge.
      vec4 arch = taper((dist-box.w-0.085)/0.148,outwards/0.148);
      vec4 tip = taper((box.y-along-0.052)/0.16,-end/0.16);
      vec4 side = times(times(skin,arch),times(top,times(sill,tip)));
      press(p,n,-flank,times(side,dent));
    }
  }

  // Bend a cross-member between its two mounts. Keep the displacement
  // linear across its width so even long strips of trim stay attached.
  float support = box.z + box.w + 0.08;
  vec2 mount = p.z > 0.0 ? data[1].xy : data[1].zw;
  if (along > support && mount.x + mount.y > 0.0) {
    float skew = (mount.x-mount.y)*0.5/box.x;
    vec4 travel = vec4(skew,0.0,0.0,(mount.x+mount.y)*0.5+skew*p.x);
    float span = box.y - support - 0.067;
    vec4 zone = taper((along-support)/span,end/span);
    // Keep the rear glass and wiper mount fixed. The flat panel
    // carrying the plate and tail lamps tilts about the hatch sill.
    vec4 top = taper((1.02-p.y)/0.245,-up/0.245);
    if (p.z < 0.0) {
      float tip = (0.856-p.y)/0.432;
      top = vec4(tip>0.0 && tip<1.0 ? -up/0.432 : vec3(0),clamp(tip,0.0,1.0));
    }
    vec4 shift = times(travel,top);
    vec4 reach = times(shift,zone);
    // Material above the beam bows up as the mounting points close.
    vec4 high = taper((p.y-0.50)/0.19,up/0.19);
    vec4 bow = 1.24*times(times(reach,vec4(0,0,0,1)-zone),high);
    // The two displacements share their input coordinates. Express the
    // gradient of the rise in the frame left by the longitudinal push.
    bow.xyz += reach.xyz*(dot(bow.xyz,end)/(1.0-dot(reach.xyz,end)));
    press(p,n,-end,reach);
    press(p,n,up,bow);
  }
  n = normalize(n);
}

// Integrate a constant-curvature strip from the clamp to this row.
// A half-angle chord preserves arc length and skin.y keeps the two
// faces 5.2 mm apart even at the tightest part of the curl.
void flex_guard(inout vec3 p, inout vec3 n, float bend) {
  float span = max(0.0,0.204-p.y);
  if (span == 0.0) return;
  float a = (0.21+bend) * span / 0.145;
  vec2 dir = vec2(cos(0.5*a),sin(0.5*a));
  vec2 tangent = vec2(1.0-2.0*dir.y*dir.y, 2.0*dir.x*dir.y);
  p.yz += vec2(span,0) - dir * (2.0*dir.y*span/a)
        + spot.y * vec2(-tangent.y,tangent.x-1.0);
  n.yz = mat2(tangent,vec2(-tangent.y,tangent.x)) * n.yz;
}
int guard_index(vec3 p) {
  return (p.z > 0.0 ? 0 : 2) + (p.x > 0.0 ? 0 : 1);
}
#endif

#ifdef CAR
uniform vec2 shoes; // left clutch travel and movement across to the brake

// Work in the hinged pedal frame, with the driving shoe resting flat
// against the pad. Lift the toe clear while crossing between pedals.
void footwell(inout vec3 p, inout vec3 n, uvec2 part, vec2 shoes, vec4 pedals) {
  float across = shoes.y;
  // The 601 has a shallow pedal box behind its front wheelhouses.
  float setback = badge.w == 6.0 ? 0.061 : 0.0;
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

// A moving glove needs its own velocity even when camera and chassis
// are fixed together. Use the same joint solution at both shutters.
uniform vec4 previousPose[7];
uniform float breath;

// The lap straps and the wraps around the harness bar stay fixed.
// The front straps, buckles and zip follow the same deformation as
// the jacket. Roll the normal through the changing fabric slope too.
void jacket(inout vec3 p, inout vec3 n, vec3 load, vec2 glance) {
  vec2 u = clamp((p.yz-vec2(0.56,-0.43))/vec2(0.38,0.17),0.0,1.0);
  vec2 t = u*u*(3.0-2.0*u);
  vec2 gradient = 6.0*u*(1.0-u)*t.yx/vec2(0.38,0.17);
  float weight = t.x*t.y;
  vec3 shift = upper_back(load,glance,1000.0*p.x)*0.001;
  vec3 across = vec3(1.0,weight*glance.y*0.25,-weight*glance.x*0.068);
  vec3 up = vec3(0,1,0) + gradient.x*shift;
  vec3 forward = vec3(0,0,1) + gradient.y*shift;
  n = normalize(n.x*cross(up,forward) + n.y*cross(forward,across) + n.z*cross(across,up));
  p += weight*shift;
}

void driver_pose(inout vec3 p, inout vec3 n, vec4 condition, vec4 gaze,
                 vec4 gears, vec4 grips, vec4 pedals, vec2 shoes, float rise) {
  vec3 load = shoulder_load(vec2(condition.w,gaze.w),rise);
  if (trait.z >= 31u && trait.z <= 34u) {
    jacket(p,n,load,gaze.xz);
    p.x += badge.w == 86.0 ? -0.317 : 0.317;
    return;
  }
  if (trait.z >= 35u && trait.z <= 38u) {
    footwell(p,n,trait.zw,shoes,pedals);
    p.x += badge.w == 86.0 ? -0.317 : 0.317;
  }
  // Look into the bend. The neck yields slightly to cornering loads.
  if (trait.z == 18u || trait.z == 19u || trait.z == 22u) {
    vec3 centre = vec3(badge.w == 86.0 ? -0.317 : 0.317,1.114,-0.096);
    mat2 glance = rotation(-gaze.x);
    mat2 lean = rotation(gaze.z);
    mat2 pitch = rotation(-gaze.y);
    p.yz = pitch*(p.yz+vec2(0.112,0))-vec2(0.112,0);
    n.yz = pitch*n.yz;
    p.xz = glance*p.xz;
    n.xz = glance*n.xz;
    p.xy = lean*(p.xy+vec2(0,0.112))-vec2(0,0.112);
    n.xy = lean*n.xy;
    p += centre + vec3(0,0.001*load.y,0.0017*rise);
    p.x -= clamp(condition.w * 0.0014,-0.015,0.015);
    p.z -= clamp(gaze.w * 0.002,-0.024,0.024);
  }
  // The cabin frame looks along +z with +x to the driver's right.
  // Reflect x once at the wheel, including the selector on the 601.
  if (wheelCentre || trait.z >= 40u || trait.z == 23u || trait.z == 24u) {
    float seat = badge.w == 86.0 ? 1.0 : -1.0;
    vec3 hub = steering_hub(-seat);
    bool columnShift = badge.w == 6.0;
    mat2 rake = rotation(column_rake);
    mat2 turn = rotation(condition.x);
    vec2 lever = travel(gears.xyz,columnShift,seat);
    if (trait.z == 24u && !columnShift) {
      vec3 joint = vec3(0.0,0.398,0.285);
      vec3 handle = floor_knob(-seat,lever);
      vec3 knob = hub + vec3(-handle.x,rake*handle.yz)*0.001;
      move_stick(p,n,knob-joint,0.247,trait.w);
      p += joint;
    } else {
      if (trait.z >= 40u) {
        if (trait.z == 49u) parking_lever(p,n,seat,trait.w == 255u,pedals.y,columnShift);
        else steer_arm(p,n,trait.zw-uvec2(32u,0u),spot.y,turn,seat,columnShift,gears,grips,lever,pedals.xy,load,gaze.xz);
        p *= 0.001;
        p.x = -p.x;
        n.x = -n.x;
      } else if (trait.z == 24u) {
        p.x = -p.x;
        n.x = -n.x;
        mat2 tilt = rotation(-lever.y);
        p.xy = tilt*p.xy;
        n.xy = tilt*n.xy;
        p += vec3(-0.236,-0.012,lever.x*0.001);
      } else {
        if (wheelCentre) {
          p *= vec3(-0.001,0.001,0.001);
          n.x = -n.x;
        }
        p.xy = transpose(turn)*p.xy;
        n.xy = transpose(turn)*n.xy;
      }
      p.yz = rake*p.yz;
      n.yz = rake*n.yz;
      p += hub;
    }
  }
}

#ifdef AXLES
uniform vec3 axlePose[32]; // four pairs of current and previous poses
uniform vec4 axleLoad[8];  // casing and flex for each wheel
flat out vec4 casing;
#else
uniform vec4 casing;      // free radius, tyre section, mud and surface water
#endif
uniform vec4 flex;        // now and previous: vertical sag, lateral shear
uniform vec3 pavement[2]; // normals to the contact plane, in world space

vec3 loaded_tyre(vec3 p, vec3 up, vec2 shift, inout vec3 normal) {
  // The belt follows the road plane. Let the tyre bulge under load
  // but leave the bead at the rim and the wheel itself untouched.
  float r = casing.x;
  // The cut tread carries physical depth below the running face.
  // Flatten the belt under load without filling the drainage channels.
  float depth = spot.y < -0.5 ? spot.x : 0.0;
  float d = r + dot(up,p) - depth;
  float tread = smoothstep(r-0.09,r-0.04,length(p.yz));
  float close = 1.0-smoothstep(0.0,0.126,d);
  float side = smoothstep(0.21,0.50,abs(p.x)/casing.y);
  p.x += tread*close*(shift.y + sign(p.x)*shift.x*0.49*side);
  float sink = shift.x-r-dot(up,p)+depth;
  p += up*max(0.0,sink);
  float contact_mix = smoothstep(-0.002,0.003,sink);
  if (spot.y < -0.5) contact_mix *= smoothstep(0.13,0.82,-dot(normal,up));
  normal = normalize(mix(normal,-up,contact_mix*0.97));
  return p;
}
#endif

void main() {
  vec3 p = place;
  vec3 n = face.xyz;
  vec3 old;
  float seed = 0.0;
#ifdef AXLES
  int slot = gl_InstanceID;
  int i = 8*slot;
  mat3 axes = mat3(axlePose[i],axlePose[i+1],axlePose[i+2]);
  mat3 prior = mat3(axlePose[i+4],axlePose[i+5],axlePose[i+6]);
  casing = axleLoad[2*slot];
  vec4 shift = axleLoad[2*slot+1];
  vec3 last = p;
  if (trait.z == 8u && trait.w == 255u) {
    vec3 last_n = n;
    last = loaded_tyre(p,transpose(prior)*pavement[1],shift.yw,last_n);
    p = loaded_tyre(p,transpose(axes)*pavement[0],shift.xz,n);
  }
  old = prior * last + axlePose[i+7];
  p = axes * p + axlePose[i+3];
  n = axes * n;
#elif defined(STAND)
  seed = fract(abs(stand.w)) / 0.99;
  #ifdef CAPTURE
  float turn = captureAngle;
  #else
  float turn = seed * 97.0;
  #endif
  mat2 spin = mat2(cos(turn), sin(turn), -sin(turn), cos(turn));
  #ifdef LOW_COST
  const float switch_at = 17.0;
  #else
  const float switch_at = 36.0;
  #endif
  float distance_xz = distance(stand.xz, eye.xz);
  #if (!defined(OUTSIDE) && (defined(LEAF) || defined(FAR))) || (defined(SHADOW) && defined(LEAF))
  #ifdef SHADOW
  crown = 0.0;
  #else
  crown = smoothstep(0.78*switch_at,switch_at,distance_xz)
        * (1.0-smoothstep(164.0,190.0,distance_xz));
  #endif
  #ifdef LEAF
  // The same stipple fades the extra wood and its shadow.
  #ifdef LOW_COST
  if (trait.z >= 4u) crown = smoothstep(8.5,11.0,distance_xz);
  #else
  if (trait.z >= 4u) crown = smoothstep(13.5,17.0,distance_xz);
  #endif
  #endif
  #endif
  #ifdef FAR
  float high = floor(abs(stand.w)) / 16.0;
  vec3 to = stand.xyz - viewer;
  vec2 side = normalize(vec2(-to.z, to.x) + 1.0e-5);
  #ifndef OUTSIDE
  // The ones close by stand here in full.
  if (distance_xz < 0.78*switch_at || distance_xz > 190.0) high = 0.0;
  #endif
  float span = stand.w < 0.0 ? 1.02 : 0.60;
  float width = (0.75 + seed * 0.56)*2.0*span;
  float y = (place.y + 0.02)*(1.12/1.02) - 0.055;
  p = stand.xyz + vec3(side.x * place.x * width, y, side.y * place.x * width) * high;
  p.xz += spin * (vec2(fract(seed * 37.0) - 0.5, fract(seed * 103.0) - 0.5) * (0.058*y*high));
  n = normalize(vec3(-to.x, 0.0, -to.z));
  #elif defined(GRASS)
  float high = floor(stand.w) / 1024.0;
  bool stone = trait.z == 14u;
  bool litter = trait.z == 3u;
  bool shrub = trait.z == 2u;
  bool chip = stone && high < 0.13;
  float end = litter || chip ? 20.0 : 42.0;
  // Large bushes and boulders still shape the silhouette of the bank
  // across a clearing. Keep them longer than the small shoots below.
  if (shrub) end = mix(70.0,148.0,smoothstep(0.65,1.56,high));
  if (stone && !chip) end = mix(45.0,96.0,smoothstep(0.36,1.48,high));
  float gone = 1.0 - smoothstep(end * 0.62, end, distance_xz);
  if (stone) {
    vec3 scale = vec3(0.66 + seed * 0.79, 0.39 + fract(seed * 78.9) * 0.68,
                      0.61 + fract(seed * 81.1) * 0.59);
    p.xz += p.y * vec2(fract(seed*12.7), fract(seed*31.4)) * 0.37;
    p.y += place.z * (fract(seed*18.31)-0.5) * 0.31;
    p *= scale;
    n = normalize(n / scale);
  } else if (!litter) {
    p.xz *= 0.81 + fract(seed * 27.1) * 0.54;
    p.y *= 0.82 + fract(seed * 53.0) * 0.38;
    p.xz += p.y * vec2(fract(seed * 9.91) - 0.5, fract(seed * 29.8) - 0.5) * 0.28;
  }
  p.xz = spin * p.xz;
  p = stand.xyz + p * (high * gone);
  n.xz = spin * n.xz;
  #else
  float high = floor(abs(stand.w)) / 16.0;
  #ifndef CAPTURE
  if (distance_xz > switch_at) high = 0.0;
  #endif
  if (trait.z == 1u) {
    // All three sprays of a bough carry the same growth code.
    // Vary their length, azimuth and sag together around the stem.
    #ifdef CAPTURE
    float form = captureForm;
    #else
    float form = fir_form(seed, high);
    #endif
    float branch = float(trait.w);
    vec3 change = fract(vec3(0.0731,0.0417,0.1319)*branch
                      + (form+0.71)*vec3(0.728,0.37,0.618))-0.5;
    float lift = 0.046 + form * 0.050;
    #ifndef CAPTURE
    // Fine differences between trees of the same age are only visible
    // close up. Let them settle to the baked profile in the fade band.
    float nearby = 1.0 - smoothstep(switch_at*0.52,switch_at*0.94,distance_xz);
    vec3 detail = fract(vec3(0.113,0.076,0.121) * branch
                      + vec3(7.7,23.2,45.1) * seed) - 0.5;
    change += detail * (nearby * 0.42);
    lift += (fract(seed * 27.3) - 0.5) * 0.036 * nearby;
    #endif
    vec2 radial = p.xz - vec2(sin(p.y*6.0)*0.005,p.y*p.y*0.016);
    float side = length(radial);
    float top = smoothstep(0.50, 0.94, p.y);
    // Upper whorls spread into gaps in the canopy. A narrow, drooping
    // crown keeps a taller leader than one that spreads out in the light.
    float broad = mod(form, 2.0);
    float reach = mix(0.86, 1.03, broad) + (0.12 + 0.41*broad)*top;
    float sag = change.y*0.41 - 0.24*(1.0-broad);
    float twist = change.z*0.46;
    p.y += (1.0-p.y)*lift + sag*side;
    p.xz = vec2(sin(p.y*6.0)*0.005,p.y*p.y*0.016)
         + (reach+change.x*0.41)*radial + twist*vec2(-radial.y,radial.x);
    n.y -= sag*0.91;
    n.xz += twist*vec2(-n.z,n.x);
  }
  if (trait.z == 2u || trait.z == 3u) {
    // The cherry forks and their leaves share the trunk's bend. Change
    // the spread and twist through the crown without opening the joints.
    #ifdef CAPTURE
    float shape = captureForm - 7.0;
    #else
    float shape = floor(fract(seed * 5.53) * 3.0) - 1.0;
    #endif
    float height = 1.035 - abs(shape)*0.041;
    float angle = shape * p.y * 0.43;
    mat2 coil = mat2(cos(angle), sin(angle), -sin(angle), cos(angle));
    vec2 spread = vec2(0.963 - 0.070*shape, 0.976 + 0.054*shape);
    vec2 arm = coil * (p.xz * spread);
    vec2 lean = vec2(-0.080,0.039)*shape;
    p.xz = arm + lean*p.y*p.y;
    n.xz = coil*(n.xz/spread);
    vec2 gradient = 2.0*p.y*lean + 0.43*shape*vec2(-arm.y,arm.x);
    n.y = (n.y - dot(n.xz,gradient))/height;
    p.y *= height;
  }
  #ifndef CAPTURE
  // Keep the forks attached while changing the length of each snag.
  if (trait.z >= 4u) {
    float growth = fract(41.3 * seed + 0.073 * float(trait.w));
    p.xz *= trait.z == 4u ? 0.84 + growth*0.32 : 0.42 + growth*0.81;
  }
  p.xz *= 0.75 + seed * 0.56;
  p.xz += p.y * vec2(fract(seed * 37.0) - 0.5, fract(seed * 103.0) - 0.5) * 0.058;
  #endif
  p.xz = spin * p.xz;
  p = p * high + stand.xyz;
  n.xz = spin * n.xz;
  #endif
  old = p;
  #ifdef GRASS
  float bend = stone || litter ? 0.0 : place.y * place.y * high * 0.085 * gone;
  #else
  float bend = place.y * place.y * min(1.0, high) * 0.10;
  #ifdef LEAF
  // Small tips move more than the centre of the tree. Evaluate
  // the same deflection at both ends of the shutter interval.
  if (trait.z == 1u) bend += length(place.xz) * min(1.0, high) * 0.186;
  #endif
  #endif
  #ifndef CAPTURE
  p += sway(stand.xyz, bend, seed, eye.w);
  old += sway(stand.xyz, bend, seed, eye.w - reach.w);
  #endif
#else
  // The coarse inner hills stay buried under the gravel and the
  // finely sampled valley floor within the camera's immediate reach.
  if (trait.z == 1u && spot.x < 0.0)
    p.y -= 90.0 * (1.0 - smoothstep(92.0,170.0,distance(eye.xz,p.xz)));
  #if defined(CAR) && !defined(BONNET)
  if (inPanel) {
    if (!mount_panel(p,n,badge.w == 6.0)) {
      gl_Position = vec4(2.0,2.0,2.0,1.0);
      return;
    }
    float side = badge.w == 86.0 ? -1.0 : 1.0;
    // The cockpit hub is 68 mm off the eye, at (-265,532) in yz.
    // Register the whole unit to the same point on the column.
    p = (p+panel_offset)*0.001;
    p.x *= side;
    n.x *= side;
  }
  // The wheel's small printed legend only faces the cockpit camera.
  if (wheelCentre && trait.z == 7u) {
    gl_Position = vec4(2.0,2.0,2.0,1.0);
    return;
  }
  bool animated = wheelCentre || (trait.z >= 31u && trait.z != 39u) || trait.z == 18u ||
                  trait.z == 19u || (trait.z >= 22u && trait.z <= 24u);
  if (animated) {
    vec3 last = p, last_n = n;
    driver_pose(p,n,condition,gaze,gears,grips,pedals,shoes,breath);
    if (previousPose[5].z > 0.5) {
      driver_pose(last,last_n,previousPose[0],previousPose[1],previousPose[2],
                  previousPose[3],previousPose[4],previousPose[5].xy,previousPose[5].w);
    } else last = p;
    old = (model_before * vec4(last,1.0)).xyz;
  } else if (trait.z == 20u) {
    int index = guard_index(p);
    vec3 last = p, last_n = n;
    flex_guard(p,n,flaps[index]);
    if (previousPose[5].z > 0.5) flex_guard(last,last_n,previousPose[6][index]);
    else last = p;
    old = (model_before * vec4(last,1.0)).xyz;
  } else if (trait.z == 8u && trait.w == 255u) {
    vec3 last_n = n;
    vec3 last = loaded_tyre(p, transpose(mat3(model_before))*pavement[1], flex.yw, last_n);
    old = (model_before * vec4(last,1.0)).xyz;
    p = loaded_tyre(p, transpose(mat3(model))*pavement[0], flex.xz, n);
  } else
  #endif
  #ifdef CAR
  if (trait.z == 25u) {
    bool rear = trait.w == 128u;
    vec4 pane = rear ? hatch : windscreen;
    vec3 x = vec3(rear || badge.w==86.0 ? -1.0 : 1.0,0,0);
    vec3 y = vec3(0,pane.zw);
    vec3 z = vec3(0,-y.z,y.y) * (rear ? -1.0 : 1.0);
    vec2 pin = rear ? HATCH_PIN : wiper_pin(float(trait.w)/255.0);
    vec3 base = vec3(0,pane.xy) + x*pin.x + y*pin.y;
    vec2 angle = rear ? vec2(hatch_angle(eye.w,badge.w),hatch_angle(eye.w-reach.w,badge.w)) : sweep.xy;
    mat3 swung = blade_frame(x,y,z,angle.x);
    vec3 arm = place;
    // Keep the triangle winding when mirroring the right hand drive linkage.
    if (!rear && x.x < 0.0) { arm.x = -arm.x; n.x = -n.x; }
    p = base + swung*arm;
    n = swung*n;
    vec3 last = base + blade_frame(x,y,z,angle.y)*arm;
    old = (model_before * vec4(last,1.0)).xyz;
  } else
  #endif
  {
    vec3 last = p;
    #if defined(CAR) || defined(SHADOW)
    if (face.w > 0.5) {
      // The cover, surround, lens and fasteners share one pivot.
      // Swing both ends of the velocity vector in the car's frame.
      mat2 swing = mat2(buckets.y,buckets.x,-buckets.x,buckets.y);
      mat2 prior = mat2(buckets.w,buckets.z,-buckets.z,buckets.w);
      p.yz = pod_axis.xy + swing*(p.yz-pod_axis.xy);
      n.yz = swing*n.yz;
      last.yz = pod_axis.xy + prior*(last.yz-pod_axis.xy);
    }
    if (folded != 0 && trait.z != 20u && trait.z != 25u) {
      crumple(p,n,folds);
      #ifdef CAR
      if (folded == 2) {
        vec3 unused = n;
        crumple(last,unused,lastFolds);
      } else last = p;
      #endif
    }
    #endif
    old = (model_before * vec4(last,1.0)).xyz;
  }
  #ifndef CAR
  #ifdef SHADOW
  if (trait.z == 20u) {
    float bend = flaps[guard_index(p)];
    flex_guard(p,n,bend);
  }
  #endif
  if (trait.z == 26u || trait.z == 27u) {
    old += gust(place,trait.z,spot,eye.w-reach.w);
    p += gust(place,trait.z,spot,eye.w);
  }
  #endif
  p = (model * vec4(p, 1.0)).xyz;
  n = mat3(model) * n;
#endif
  local = place;
  face_local = face.xyz;
  at = p - eye.xyz;
  facing = n;
  skin = spot;
  colour = vec4(tint.rgb * tint.rgb, seed);
  made = trait;
  #if defined(CAR) && !defined(BONNET) && !defined(AXLES)
  if (trait.z == 19u) {
    // Undo the roll, glance and pitch in reverse order. Interpolate the
    // unnormalised viewing ray, so perspective holds across the shield.
    vec3 ray = at*mat3(model);
    ray.xy = rotation(-gaze.z)*ray.xy;
    ray.xz = rotation(gaze.x)*ray.xz;
    ray.yz = rotation(gaze.y)*ray.yz;
    face_local = ray;
  }
  if (inPanel) {
    made.z = 50u + trait.z;
    if (badge.w != 86.0) skin.x = 1.0-skin.x;
  }
  if (wheelCentre) {
    made.zw = uvec2(23u,230u);
    local *= 0.001;
  }
  #endif
  #ifdef FAR
  made.w = stand.w < 0.0 ? 6u + uint(fract(seed * 5.53) * 3.0) : uint(fir_form(seed, high));
  #endif
#ifdef OUTSIDE
  gl_Position = view * vec4(p - eye.xyz, 1.0);
#else
  gl_Position = lens * vec4(at, 1.0);
  now = lens_still * vec4(at, 1.0);
  before = lens_before * vec4(old - eye.xyz, 1.0);
#endif
}
