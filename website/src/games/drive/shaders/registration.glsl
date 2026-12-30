#if defined(CAR) && !defined(SHADOW)
// Two cosine factors over squared distance, integrated across a uniformly
// lit slot. Work in plate coordinates in millimetres. Clip the line to
// the visible hemisphere of the local normal before integrating, so the
// lower shoulder of each pressed letter can fall into shadow.
float slot_light(vec3 d, float half_width, vec3 n) {
  float side = dot(d.yz,n.yz);
  vec2 x = d.x + vec2(-half_width,half_width);
  if (min(n.x*x.x,n.x*x.y)+side < 0.0) {
    if (max(n.x*x.x,n.x*x.y)+side <= 0.0) return 0.0;
    if (n.x > 0.0) x.x = -side/n.x;
    else x.y = -side/n.x;
  }
  float r2 = dot(d.yz,d.yz);
  float q = inversesqrt(r2);
  vec2 inv = 1.0/(r2+x*x);
  vec2 sum = (x*inv + atan(x*q)*q)*(side/r2) - inv*n.x;
  float aim = max(dot(d.yz,vec2(0.96,0.28)),0.0);
  return max(0.0,sum.y-sum.x)*(0.25/half_width)*aim;
}

// The last two rows of pictures.letters contain the plate dies.
// Red is a distance on an eight-unit grid, scaled by 0.62 per unit.
// Green is coverage. Leave the padded border blank rather than
// sending an unbounded position into the corner of the glyph.
vec2 emboss(int index, vec2 p, vec2 cell, vec2 dx, vec2 dy) {
  vec2 step_size = vec2(1,-1)/cell;
  vec2 st = p*step_size;
  if (max(abs(st.x),abs(st.y)) > 0.465) return vec2(0,10);
  vec2 ink = imprint(float(64+index),0.5+st,dx*step_size,dy*step_size);
  return vec2(ink.x,ink.y*sqrt(cell.x*cell.y)/(8.0*0.62));
}

vec2 serial(vec2 p, vec2 dx, vec2 dy, float pixel) {
  // 品川 55 above せ 86-08.
  int glyph;
  vec2 cell, centre;
  if (p.y > 24.0) {
    if (p.x < -25.5) {
      glyph = 22;
      centre = vec2(-42,45);
      cell = vec2(33);
    } else if (p.x < 6.0) {
      glyph = 23;
      centre = vec2(-9,45);
      cell = vec2(34);
    } else {
      glyph = 5;
      centre = vec2(p.x < 34.0 ? 21.5 : 46.5,45);
      cell = vec2(30,34);
    }
  } else if (p.x < -97.0) {
    glyph = 24;
    centre = vec2(-124,-18);
    cell = vec2(46);
  } else if (abs(p.x-24.0) < 16.0) {
    float dash = box(p,vec2(24,-20),vec2(11.9,4.7),1.0);
    return vec2(filled(dash,pixel),dash);
  } else {
    bool left = p.x < 24.0;
    bool outer = abs(p.x-24.0) > 68.0;
    glyph = outer ? 8 : left ? 6 : 0;
    centre = vec2(24.0 + (left ? -1.0 : 1.0)*(outer ? 94.0 : 42.0),-20);
    cell = vec2(70,93);
  }
  return emboss(glyph,p-centre,cell,dx,dy);
}

vec2 print_plate(vec2 p, vec2 size, vec2 dx, vec2 dy, float pixel, inout vec3 dye) {
  // 0..9, A B G K M O R S T W X -, then 31 for an empty cell.
  const int text[45] = int[](
    18,14,16,31, 0, 6,21, 0, 1,  // TMR 06-01
     2, 0, 5,31,16,10,31, 2, 5,  // 205 RA 25
    19,15,11,31,12,31, 1, 8, 4,  // WOB G 184
    13,31,16,17,31, 2, 0, 0, 0,  // K RS 2000
    14,31,20,10,31, 1, 9, 8, 5   // M XA 1985
  );
  bool east = badge.w == 6.0;
  bool french = badge.w == 21.0;
  bool golf = badge.w == 9.0;
  float pitch = (size.x-47.0)/9.0;
  float slot = clamp(floor(p.x/pitch+4.5),0.0,8.0);
  int row = east ? 0 : french ? 1 : golf ? 2 : badge.w == 18.0 ? 3 : 4;
  int glyph = text[row*9+int(slot)];
  vec2 at = p-vec2((slot-4.0)*pitch,0);
  vec2 ink = emboss(glyph,at,vec2(pitch*1.27,size.y-17.0),dx,dy);
  // Inspection and district seals between the prefix and serial.
  if (!east && !french) {
    vec2 stamp = vec2(p.x+(golf ? 1.0 : 3.0)*pitch,abs(p.y)-17.5);
    float r = length(stamp);
    float seal = filled(r-13.9,pixel);
    vec3 paint = p.y > 0.0 ? vec3(0.27,0.39,0.60) : vec3(0.63,0.24,0.15);
    float ring = filled(abs(r-10.6)-0.58,pixel);
    dye = mix(dye,paint*(1.0-0.80*ring),seal);
    ink.x = max(ink.x,seal);
  }
  return ink;
}

void registration(inout Skin s) {
  bool japan = badge.w == 86.0;
  bool french = badge.w == 21.0;
  bool rear = local.z < 0.0;
  float way = rear ? -1.0 : 1.0;
  vec2 size = vec2(made.xy)+vec2(300,0);
  vec2 p = (skin-0.5)*size;
  vec2 dx = dFdx(p), dy = dFdy(p);
  float pixel = max(0.01,max(length(dx),length(dy)));
  vec3 base = french ? vec3(0.0068) : vec3(0.807,0.817,0.756);
  vec3 dye = japan ? vec3(0.006,0.057,0.033) : french ? vec3(0.69,0.68,0.64) : vec3(0.0085);
  vec2 ink = japan ? serial(p,dx,dy,pixel) : print_plate(p,size,dx,dy,pixel,dye);
  float rim = abs(box(p,vec2(0),size*0.5-4.4,japan ? 6.4 : 4.3))-1.73;
  if (!japan) ink.x = max(ink.x,filled(rim,pixel));
  float height = 1.22*(1.0-smoothstep(-0.55,1.56,ink.y));
  height += 0.94*(1.0-smoothstep(-0.56,1.41,rim));
  s.tint = mix(base,dye,ink.x);
  s.rough = mix(0.346,0.296,ink.x);

  // Fasteners. A rolled washer, a split reflection across the cross
  // recess and a larger seal on the left rear fixing in Japan.
  bool cap = japan && rear && p.x < 0.0;
  vec2 bolt = vec2(abs(p.x),p.y)-(japan ? vec2(105,53.5) : vec2(size.x*0.5-14.6,0));
  float r = length(bolt);
  float radius = cap ? 12.6 : 6.6;
  float seam = abs(r-radius+1.6);
  float crosscut = max(min(abs(bolt.x),abs(bolt.y))-0.72,r-3.1);
  float recess = cap ? seam-0.51 : crosscut;
  float steel = filled(r-radius,pixel);
  float trench = filled(min(recess,seam-0.44),pixel);
  s.tint *= 1.0-0.45*filled(r-radius-0.75,pixel);
  s.tint = mix(s.tint,vec3(0.40,0.39,0.36)*(1.0-0.91*trench),steel);
  s.rough = mix(s.rough,0.208,steel);
  height += (cap ? 2.45 : 1.07)*(1.0-smoothstep(radius-1.10,radius+0.12,r));
  height += 1.83*(1.0-smoothstep(0.0,radius-1.5,r));
  height -= 0.74*(1.0-smoothstep(-0.3,0.42,recess));

  // Invert the screen-to-plate Jacobian to get millimetres of rise
  // per millimetre of run, even from an oblique angle. Ease the normal
  // back to the actual rolled edge before the pressings alias.
  vec2 dh = vec2(dFdx(height),dFdy(height));
  float det = dx.x*dy.y-dx.y*dy.x;
  vec2 grad = vec2(dy.y*dh.x-dx.y*dh.y,dx.x*dh.y-dy.x*dh.x);
  grad *= sign(det)/max(1.0e-8,abs(det));
  grad *= smoothstep(0.64,0.98,way*face_local.z)*(1.0-smoothstep(0.86,3.8,pixel));
  vec3 n = normalize(vec3(-grad,1.0));
  // Match the pressed ribs to the inclination of each rear plate.
  float rake = japan ? 0.25 : badge.w == 9.0 ? 0.30 : 0.0;
  vec3 up = normalize(vec3(0,1,rear ? rake : 0.0));
  s.n = normalize(s.n-mat3(model)*(vec3(way*grad.x,0,0)+up*grad.y));
  s.open *= 1.0-0.22*filled(abs(ink.y-1.5)-0.58,pixel);

  float lamp = 0.0;
  if (rear) {
    // Mouldings stores the actual offsets in the vertex colour.
    vec3 slot = 255.0*sqrt(max(colour.rgb,vec3(0)));
    // Reflect the receiver and its embossed normal for upward light.
    vec2 receiver = p;
    if (slot.z > 127.5) {
      slot.z -= 128.0;
      receiver.y = -receiver.y;
      n.y = -n.y;
    }
    vec3 d = slot-vec3(receiver,height);
    float span = float(made.w);
    lamp = slot_light(d,span,n)+slot_light(d-vec3(2.0*slot.x,0,0),span,n);
    lamp *= 2300.0*smoothstep(0.0,0.62,-face_local.z);
  }
  s.stuff = 8.0+4.0*lamp;
}
#endif
