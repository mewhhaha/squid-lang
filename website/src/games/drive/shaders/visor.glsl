#if defined(CAR) && !defined(BONNET)
// The visor is already a curved mesh. Trace only the tiny part of the
// driver enclosed by it. Coordinates are millimetres in helmet space.
// The two eyes and the bridge sit at different depths even in profile.
uniform vec4 sight; // horizontal and vertical slopes, lid closure, pupil radius in mm

// A smooth union of quadrics. xyz is the gradient of the implicit
// surface w. The same gradient gives the intersection and the normal.
vec4 dome(vec3 p, vec3 centre, vec3 extent, float radius) {
  vec3 q = (p-centre)/extent;
  return vec4(q/extent,0.5*(dot(q,q)-1.0))*radius;
}
vec4 join_skin(vec4 a, vec4 b, float width) {
  float h = clamp(0.5+0.5*(a.w-b.w)/width,0.0,1.0);
  vec4 c = mix(a,b,h);
  c.w -= width*h*(1.0-h);
  return c;
}
vec4 brow(vec3 p) {
  float side = sign(p.x);
  p.x = abs(p.x);
  vec4 h = dome(p,vec3(0,5,-4),vec3(80,115,94),90.0);
  h = join_skin(h,dome(p,vec3(30,-15,49),vec3(44,40,42),40.0),9.0);
  h = join_skin(h,dome(p,vec3(25,30,51),vec3(44,19,44),32.0),10.0);
  h = join_skin(h,dome(p,vec3(0,1.5,83),vec3(12,34,17),16.0),12.0);
  h = join_skin(h,dome(p,vec3(0,-11,94),vec3(14,17,14),14.0),10.0);
  h = join_skin(h,dome(p,vec3(32,11,76.8),vec3(17,17,14.4),15.0),11.0);
  h.x *= side;
  return h;
}

float eyelash(float dist, float width, float aa) {
  return 1.0-smoothstep(width-aa,width+aa,abs(dist));
}

// Recess the pupil behind a wet cornea. The iris rotates with the gaze,
// the reflected line of sky stays on the convex outer surface.
vec3 cornea(vec3 sphere, vec3 ray, vec3 target, float aa, float shade, float seed) {
  vec3 across = normalize(vec3(target.z,0,-target.x));
  vec2 p = vec2(dot(sphere,across),dot(sphere,cross(target,across)));
  float r = length(p);
  float fibre = atan(p.y,p.x+0.0001);
  float iris = mix(1.0,smoothstep(5.95-aa,6.45+aa,r),smoothstep(8.7,11.0,dot(target,sphere)));
  float pupil = smoothstep(sight.w-aa,sight.w+aa,r);
  vec3 sclera = vec3(0.39,0.34,0.31)*mix(1.0,0.44,smoothstep(7.5,13.3,r));
  vec3 hue = mix(vec3(0.094,0.047,0.016),vec3(0.061,0.142,0.13),smoothstep(0.37,0.95,seed));
  float spokes = 0.095*sin(fibre*37.0+r*0.52)+0.13*sin(fibre*62.0-r*0.79);
  hue *= (1.0+spokes*(1.0-smoothstep(0.06,0.42,aa)))*(1.0-smoothstep(4.6,6.05,r));
  vec3 wet = mix(vec3(0.004)+hue*pupil,sclera,iris);
  wet *= shade;
  vec3 sky = reflect(ray,sphere/13.3);
  float window = smoothstep(0.04,0.35,sky.y)*(1.0-smoothstep(0.49,0.74,sky.y))*smoothstep(-0.15,0.54,sky.z);
  float spot = max(0.0,dot(sky,vec3(-0.247,0.328,0.911)));
  wet += vec3(0.68,0.82,1.0)*(0.08*window+1.6*pow(spot,360.0));
  return wet;
}

vec3 eyes(vec3 atRest, vec3 direction, float number, float aa) {
  vec3 ray = normalize(direction);
  vec3 p = atRest*1000.0;
  // Parallel surfaces would merely slide the ray sideways. Use the
  // second normal at the 3.2 mm inner wall to retain the slight bend.
  float rake = max(p.y-15.0,0.0);
  vec3 normal = normalize(vec3(p.x/139.0,0.092+0.0045*rake,p.z/163.0));
  vec3 inside = refract(ray,normal,1.0/1.58);
  p += inside*(3.2/max(0.65,-dot(inside,normal)));
  vec3 inner = normalize(vec3(p.x/135.8,0.092+0.0045*max(p.y-15.0,0.0),p.z/159.8));
  vec3 leaving = refract(inside,inner,1.58);
  if (dot(leaving,leaving)<0.1) return vec3(0.008,0.012,0.018);
  ray = leaving;

  // Step from the bounding sphere using a quadratic estimate of
  // clearance along the ray. Its curvature term slows the approach at
  // grazing angles where a plain tangent can skip the nose. Most rays
  // stop well before the limit. A miss sees the dark helmet padding.
  vec3 lining = vec3(0.008,0.011,0.016);
  float near = dot(p,ray);
  float disc = near*near-dot(p,p)+121.0*121.0;
  if (disc<0.0 || near>=0.0) return lining;
  vec3 point = p-ray*(near+sqrt(disc));
  vec4 hit;
  for (int i=0;i<48;i++) {
    hit = brow(point);
    if (abs(hit.w)<0.00003) break;
    float slope = dot(hit.xyz,ray);
    const float curvature = 0.18;
    float v = sqrt(max(0.0,slope*slope+2.0*curvature*hit.w));
    float jump = (v+slope)/curvature;
    point += ray*clamp(jump,-1.0,12.0);
    if (point.z<38.0) return lining;
  }
  if (abs(hit.w)>0.0002) return lining;
  vec3 n = normalize(hit.xyz);
  vec3 centre = vec3(32.0*sign(point.x),11.0,76.8);
  float x = abs(point.x);
  float y = point.y;
  vec2 q = vec2(x-32.0,y-11.0);
  float seed = fract(number*0.735+0.125);
  float weave = hash12(floor(point.xy*3.0));
  float pores = mix(weave,0.5,smoothstep(0.10,0.88,aa));
  float light = max(0.0,dot(n,vec3(0.225,0.48,0.848)));
  float fill = 0.20+0.80*light;
  vec3 skin = mix(vec3(0.52,0.236,0.127), vec3(0.21,0.066,0.029),smoothstep(0.22,0.83,seed));
  skin *= fill*(0.913+0.174*pores);
  // Let the upper lid travel part of the way with the iris. The outer
  // canthus and the arch of the brow vary a little between drivers.
  float u = q.x/13.1;
  float curve = max(0.0,1.0-u*u);
  float corner = (1.14+0.72*seed)*u-0.6;
  float lower = corner-3.25*pow(curve,0.74);
  float upper = corner+(5.15+4.1*sight.y-0.44*seed)*pow(curve,0.77)-1.32*u*curve;
  float blink = sight.z;
  upper = mix(upper,lower+1.1*curve,blink);
  lower += blink*curve*1.1;
  float lid = min(min(upper-q.y,q.y-lower),13.1-abs(q.x));
  float socketShade = 1.0-smoothstep(5.0,16.0,length(q*vec2(0.67,1.0)));
  skin *= 1.0-0.62*socketShade;
  skin *= 1.0-0.46*eyelash(q.y-upper-3.4,0.62,aa)*curve;
  skin *= 1.0-0.28*eyelash(q.y-lower+3.1,0.54,aa)*curve;
  skin += vec3(0.11,0.057,0.03)*eyelash(q.y-lower+1.2,0.56,aa)*curve;
  // Taper the eyebrows toward the temples.
  float arch = 0.56*sign(point.x)+1.4*seed;
  float arc = q.y - (13.2+arch+0.11*q.x-0.0095*q.x*q.x);
  float tuft = smoothstep(10.0,18.5,x)*(1.0-smoothstep(38.0,58.0,x));
  float root = eyelash(arc+1.3*(pores-0.5),3.1*tuft,aa+1.1);
  skin *= 1.0-root*(0.84+0.30*(pores-0.5))*smoothstep(0.0,0.28,tuft);
  float cornerShade = smoothstep(11.9,14.2,q.x)*(1.0-smoothstep(14.2,21.0,q.x));
  skin *= 1.0-cornerShade*(0.26*eyelash(q.y+0.19*q.x-3.13,0.21,aa)
                         + 0.22*eyelash(q.y-0.14*q.x+1.54,0.27,aa));
  skin *= 1.0-0.80*eyelash(q.y-upper,0.73,aa)*smoothstep(0.0,0.23,curve);
  if (lid > -aa && point.z>76.0) {
    vec3 aim = normalize(vec3(sight.xy,1.0));
    vec3 eye = point-centre;
    float b = dot(eye,ray);
    float h = b*b-dot(eye,eye)+13.3*13.3;
    vec3 sphere = eye-ray*(min(0.0,b)+sqrt(max(0.0,h)));
    sphere = normalize(sphere)*13.3;
    float lidShade = mix(0.06,0.62,smoothstep(0.0,5.2,upper-q.y));
    float duct = mix(0.25,1.0,smoothstep(-13.0,-6.3,q.x));
    float visible = smoothstep(-6.0,7.0,h)*smoothstep(0.0,2.1,-b);
    vec3 ivory = vec3(0.157,0.118,0.096)*lidShade*duct;
    vec3 wet = mix(ivory,cornea(sphere,ray,aim,aa,lidShade*duct,seed),visible);
    wet *= smoothstep(-0.2,2.4,lid+1.1);
    skin = mix(skin, wet, smoothstep(-aa,aa,lid)*(1.0-blink*blink*blink));
  }

  // A single hemmed opening in the fireproof hood. It comes up over
  // the nose and falls below the sockets at the cheek.
  float bridge = 15.0*exp(-0.0031*x*x);
  float bottom = -10.0+bridge+0.00115*x*x;
  float top = 36.0-0.00125*x*x;
  float round_by = min(16.0,(top-bottom)*0.49);
  vec2 slit = vec2(x-60.0,max(y-top,bottom-y))+round_by;
  float seam = round_by-length(max(slit,vec2(0)))-min(0.0,max(slit.x,slit.y));
  float front = smoothstep(43.0,69.0,point.z);
  vec3 knit = vec3(0.018,0.022,0.028)*(0.56+0.44*fill)*(0.7+0.6*pores);
  float rib = cos(4.0*(x+0.38*y));
  float thread = 0.85+0.22*rib*(1.0-smoothstep(0.17,0.62,aa));
  knit *= 1.0+thread*eyelash(seam+2.9,0.52,aa);
  knit *= 1.0-0.72*eyelash(seam+5.1,0.76,aa);
  skin *= smoothstep(-1.0,6.0,seam);
  vec3 head = mix(knit,skin,smoothstep(-aa,aa,seam)*front);
  return head*mix(0.45,1.0,smoothstep(-0.18,0.77,-ray.z));
}
#endif
