#if defined(CAR) && !defined(OUTSIDE)
// Water on the paint. Keep the centre of each cap in the body frame,
// including across a rolled edge or a joint between two pressings.
vec4 centres(vec3 cell) {
  vec4 p = fract(vec4(cell,cell.z)*vec4(0.1031,0.11369,0.13787,0.09597));
  p += dot(p,p.wzxy+19.19);
  return fract((p.xxyz+p.yzzw)*p.zywx);
}

vec4 pinned(vec3 p,vec3 n,float pitch,float px) {
  // Rotate a 3D lattice through the shell so the apparent density
  // stays much the same on the roof, the flanks and the valances.
  const mat3 turn = mat3(1,-2,2, 2,2,1, -2,1,2)/3.0;
  vec3 coord = turn*p/pitch;
  vec4 seed = centres(floor(coord));
  vec3 delta = ((fract(coord)-0.25-0.50*seed.xyz)*turn)*pitch;
  float separation = dot(delta,n);
  float near_surface = 1.0-smoothstep(0.083,0.151,abs(separation)/pitch);
  vec3 tangent = delta - n*separation;
  // Restrict the cap to its own cell. The normal fades to the original
  // surface below the pixel footprint instead of flashing at distance.
  float cycle = floor(62.0+94.0*seed.y)*0.001;
  float age = fract(eye.w*cycle+seed.z);
  float amount = smoothstep(0.0,0.25,age)*(1.0-smoothstep(0.84,1.0,age));
  float radius = pitch*(0.058+0.138*seed.w*seed.w)*(0.59+0.41*amount);
  float wet = smoothstep(0.1,0.82,seed.w+0.42*weather.x);
  float fraction = min(1.0,radius/px);
  float cover = pane_mask(length(tangent),radius,px)*near_surface*wet*fraction;
  cover *= 1.0-smoothstep(0.205,0.25,length(delta)/pitch);
  vec3 slope = tangent/max(length(tangent),radius);
  return vec4(slope*cover,cover);
}

// The crown rises first, spreads into a ring and collapses back
// into the thin wet coating. Keep each footprint within its square.
vec4 strike_paint(vec2 p,float px,float number) {
  vec4 hit = arrival(floor(p*8.0),number);
  if (hit.w<=0.0 || hit.z>0.129) return vec4(0.0);
  vec2 d = p-hit.xy;
  float r = length(d);
  if (r>0.025 || r<0.00005) return vec4(0.0);
  float t = hit.z/0.129;
  float energy = hit.w*(1.0-smoothstep(0.36,1.0,t));
  float radius = (0.0015+0.019*sqrt(t))*(0.6+0.4*hit.w);
  // Let the young crown break around its rim. Surface tension
  // rounds off those lobes as the outgoing ripple moves away.
  float angle = atan(d.y,d.x);
  float phase = angle-2.0*PI*hash12(hit.xy+2.17);
  float lobe = sin(11.0*phase+sin(7.0*phase));
  float young = (1.0-smoothstep(0.19,0.65,t))*(1.0-smoothstep(0.05,0.36,px/radius));
  float gap = r-radius*(1.0+young*(0.071*lobe+0.039*cos(3.0*phase)));
  float band = 0.00074+0.00131*t;
  float extent = max(px,band);
  float wave = gap/extent;
  float ridge = exp(-1.48*wave*wave);
  float teeth = 0.83+0.33*lobe*young;
  float arc = min(1.0,energy*teeth*ridge*band/extent);
  float cover = energy*(1.0-smoothstep(-extent,extent,gap));
  return vec4(d.x/r,0,d.y/r,0)*(arc*wave*3.1)+vec4(0,0,0,max(arc,cover));
}

// On the upper surfaces +v is forward and the oncoming air moves
// the drops backwards. On the sides +v is up and gravity takes over.
vec4 panel_water(vec3 q,vec3 n,float number,float travel,float px) {
  vec3 offset = vec3(0.17,0.31,0.13)*number;
  vec4 fixed_water = pinned(q+offset,n,0.014,px);
#ifndef LOW_COST
  if (px<0.0026) {
    vec4 mist = pinned(q.yzx-offset,n.yzx,0.008,px);
    fixed_water += mist.zxyw*(1.0-fixed_water.w)*(1.0-smoothstep(0.0012,0.0026,px));
  }
#endif
  float face = max(n.y,max(abs(n.z),abs(n.x)));
  float flow = smoothstep(0.71,0.91,face);
  vec3 bend = vec3(0.0);
  float film = 0.0;
  if (flow>0.0) {
    bool top = n.y==face;
    bool side = abs(n.x)==face;
    vec2 uv = top ? q.xz : side ? q.zy : q.xy;
    // The side and end panels have a shallow, rearward rake to the
    // tracks. Water drains from the roof even when the car stops.
    float rake = side ? 0.085 : sign(q.x)*0.009;
    if (!top) uv.x -= rake*uv.y;
    uv += offset.xy;
    if (!top && (side ? n.x : n.z)<0.0) uv.x += 5.91;
    float along = top ? travel*0.0045 + eye.w*0.007 : eye.w*0.074;
    vec4 water = runnel(uv,px,along);
    vec2 slope = clamp(water.xy,-1.0,1.0);
    if (!top) slope.y -= rake*slope.x;
    bend = top ? vec3(slope.x,0,slope.y) : side ? vec3(0,slope.y,slope.x) : vec3(slope,0);
    bend -= n*dot(bend,n);
    bend *= flow*water.z;
    film = flow*max(water.z,water.w);
  }
  float sky = smoothstep(-0.31,0.36,n.y);
  float exposure = mix(0.53,1.0,sky)*smoothstep(-0.76,-0.15,n.y);
  vec4 wet = (vec4(bend,film)+fixed_water*(1.0-film))*exposure;
  if (n.y>0.67 && px<0.008) {
    vec4 ring = strike_paint(q.xz,px,number);
    ring.xyz -= n*dot(n,ring.xyz);
    ring *= smoothstep(0.67,0.93,n.y)*(1.0-smoothstep(0.002,0.008,px));
    wet = wet*(1.0-ring.w)+ring;
  }
  return wet;
}
#endif
