#if !defined(CAR) && !defined(STAND) && !defined(SHADOW)
// Water sticks to the upright faces. Use world height and distance
// along the face for the same path over a sleeve and its insert.
vec4 roadside_water(vec3 w, vec3 right, float px) {
  #if !defined(MIRROR) && !defined(LOW_COST)
  if (px<0.0032) {
    vec4 wet = wet_pane(vec2(dot(w,right),w.y),max(px,0.00006));
    wet.zw *= 1.0-smoothstep(0.0013,0.0032,px);
    wet.xy /= max(1.0,length(wet.xy));
    return wet;
  }
  #endif
  return vec4(0.0);
}

// The folded top of a roadside stake sheds water towards the road.
// skin.x grows towards the ditch, skin.y measures height above soil.
void delineator(inout Skin s, vec3 w) {
  float level = skin.y-0.52*skin.x;
  float px = clamp(fwidth(level),0.0007,0.12);
  float band = filled(abs(level-0.751)-0.141,px);
  float joint = filled(abs(level-0.936)-0.0011,px);
  vec3 trim = mix(s.tint,vec3(0.007,0.009,0.012),band);
  s.tint = trim*(1.0-0.45*joint);
  s.open = mix(0.76,0.96,smoothstep(0.03,0.54,skin.y));
  s.rough = mix(0.36,0.27,band);
  #ifndef MIRROR
  vec3 right = normalize(vec3(s.n.z,0,-s.n.x));
  vec4 drops = roadside_water(w,right,0.58*length(fwidth(w)));
  drops.z *= 1.0-smoothstep(0.051,0.055,abs(skin.x));
  drops.z *= 1.0-smoothstep(0.1,0.4,abs(s.n.y));
  vec2 uv = vec2(dot(w.xz,vec2(0.72,1.29)),skin.y);
  vec3 dust = texture(grain,uv*vec2(2.4,1.8)).bga;
  vec3 runs = texture(clouds,uv*vec2(2.8,0.32)).rgb;
  float soil = (1.0-smoothstep(0.09,0.65,skin.y+0.29*(runs.b-0.5)));
  float grime = smoothstep(0.35,0.83,0.62*dust.y+0.38*runs.y);
  float mud = soil*(0.19+0.77*grime) + 0.13*grime;
  float rain = smoothstep(0.08,0.8,weather.x);
  float streak = smoothstep(0.57,0.76,runs.r);
  s.tint *= 0.79+0.28*dust.x+0.17*runs.b;
  s.tint = mix(s.tint,vec3(0.092,0.057,0.026)*(0.55+dust.r),mud);
  s.tint *= 1.0-0.17*streak*rain;
  s.rough = clamp(s.rough+0.31*mud-rain*(0.06+0.15*streak),0.10,0.75);
  s.rough = mix(s.rough,0.085,drops.z);
  s.n = normalize(s.n+(right*drops.x+vec3(0,drops.y,0))*drops.z*1.14);
  s.n = normalize(s.n+(dust-0.5)*(0.016+0.057*mud+0.027*rain*streak));
  #endif
}

// A triangular aperture over three perpendicular silvered facets.
// Resolve the direction inside acrylic onto their three axes. For
// three bounces the ray must reach each face before it emerges.
// With aperture coordinates b that test is b[i] < 2*d[i]/sum(d).
vec3 prism_limit(vec2 slope, float axial) {
  vec3 d = vec3(-0.707107*slope.x-0.408248*slope.y,
                 0.707107*slope.x-0.408248*slope.y,0.816497*slope.y);
  return vec3(2.0/3.0)+d*(1.154701/axial);
}

// Integrate the accepted area exactly once the prisms are smaller
// than a pixel. Subtract the three corners and add any overlap.
float prism_area(vec3 limit) {
  if (min(limit.x,min(limit.y,limit.z))<=0.0) return 0.0;
  vec3 missing = 1.0-limit;
  return clamp(1.0-dot(missing,abs(missing)),0.0,1.0);
}

void catseye(inout Skin s) {
  vec2 p = skin; // millimetres
  vec2 half_size = vec2(32.0,57.5);
  float px = clamp(0.75*length(fwidth(p)),0.08,52.0);
  float d = box(p,vec2(0),half_size,4.0);
  float insert = filled(d,px);
  float seat = filled(d-2.0,px)-insert;
  vec3 across = normalize(vec3(s.n.z,0,-s.n.x));
  vec3 up = cross(s.n,across);
  vec3 to = normalize(-at);
  vec4 drops = roadside_water(at+eye.xyz,across,px*0.00055);
  drops.z *= insert;
  vec3 wet = normalize(s.n+(across*drops.x+up*drops.y)*drops.z*1.32);
  // Snell at air/water, then conserve tangential wave number at
  // the flat water/acrylic interface underneath the bead.
  vec3 incident = -refract(-to,wet,1.0/1.333);
  vec2 slope = vec2(dot(across,incident),dot(up,incident))*(1.333/1.49);
  float axial = sqrt(1.0-dot(slope,slope));
  vec3 a = prism_limit(slope,axial);
  vec3 b = prism_limit(-slope,axial);
  vec2 opening = vec2(prism_area(a),prism_area(b));
  float area = 0.5*(opening.x+opening.y);
  float returned = area;
  float facets = 1.0;
  #if !defined(MIRROR) && !defined(LOW_COST)
  // Two opposed cells fit in a parallelogram. Refract the view
  // through the 1.2 mm face before choosing the cell and its facets.
  float resolve = 1.0-smoothstep(0.36,1.85,px);
  if (resolve>0.0) {
    vec2 face = p-1.2*slope/axial;
    vec2 grid = fract(vec2(0.288675*face.x-face.y/6.0,face.y/3.0));
    bool other = grid.x+grid.y > 1.0;
    if (other) grid = 1.0-grid;
    vec3 bary = vec3(1.0-grid.x-grid.y,grid);
    vec3 reach = bary-(other ? b : a);
    float hit = filled(max(max(reach.x,reach.y),reach.z),px/3.0);
    float join = filled(min(bary.x,min(bary.y,bary.z))-0.021,px/3.0);
    float cell = other ? opening.y : opening.x;
    float pass = mix(cell,hit,smoothstep(0.0,0.24,cell));
    returned = mix(area,pass,resolve);
    // A rib 2.1 percent of the triangle altitude deep covers
    // 1 - (1 - 3*0.021)^2 of each triangular opening.
    facets += resolve*(0.97*(pass-area)+0.34*(0.122-join));
  }
  #endif
  // A black gasket, rolled lip and two domed fasteners surround
  // the insert. Only the prisms send a headlight back to the car.
  vec2 bevel = abs(p)-half_size+vec2(3.0);
  vec2 bent = sign(p)*max(bevel,vec2(0.0));
  float edge = filled(abs(d+0.6)-1.5,px)*(1.0-smoothstep(1.0,4.0,px));
  vec2 stud = vec2(p.x,abs(p.y)-65.0);
  float radius = length(stud);
  float sharp = 1.0-smoothstep(1.8,5.0,px);
  float fastener = filled(radius-3.1,px)*sharp;
  float washer = filled(radius-4.1,px)*sharp;
  float crosscut = min(abs(stud.x),abs(stud.y));
  float slot = filled(crosscut-0.39,px)*filled(radius-1.8,px);
  vec2 normal = bent*(edge*0.17)+vec2(stud.x,sign(p.y)*stud.y)*(fastener*0.19);
  s.n = normalize(wet+across*normal.x+up*normal.y);
  vec3 rim = mix(vec3(0.019,0.022,0.025),vec3(0.001),seat);
  rim = mix(rim,vec3(0.095,0.083,0.064),washer);
  rim = mix(rim,vec3(0.46,0.42,0.36)*(1.0-0.94*slot),fastener);
  s.tint = mix(rim,s.tint*(0.87*facets),insert);
  s.open = 0.93-0.41*seat;
  s.rough = mix(0.38,0.145,insert)-0.08*edge-0.12*fastener;
  s.rough = mix(s.rough,0.075,drops.z);
  // The headlamp pass multiplies return by tint. Remove the
  // resolved cell pattern once so its energy survives minification.
  float gain = 1.86*returned/max(0.1,facets);
  s.stuff = insert>0.001 ? 6.0+min(1.95,gain)*smoothstep(0.0,0.32,insert) : 0.77*fastener;
}

#endif
