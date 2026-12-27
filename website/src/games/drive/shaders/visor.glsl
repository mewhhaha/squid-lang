#if defined(CAR) && !defined(BONNET)
// The visor is already a curved mesh. Trace only the tiny part of the
// driver enclosed by it. Coordinates are millimetres in helmet space.
// The two eyes and the bridge sit at different depths even in profile.
// First ray of a frozen cabin exposure. Sign identifies each eye.
// The axial distance to the shield is added in the surface pass.
float to_eye = 0.0;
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

#ifdef HELMET_LIGHT
uniform samplerCube mirror;
uniform vec4 gaze;

// Undo the viewer transform used by driver_pose. The driver's head
// can be looking well away from the centre of the windscreen.
vec3 head_turn(vec3 p) {
  p.yz = rotation(-gaze.y)*p.yz;
  p.xz = rotation(-gaze.x)*p.xz;
  p.xy = rotation(gaze.z)*p.xy;
  return p;
}

vec3 catchlight(vec3 p,vec3 sky,float side,float blur) {
  vec3 direction = head_turn(sky);
  vec3 origin = vec3(side*0.317,1.002,-0.096) + head_turn((p+vec3(0,112,0))*0.001);
  float mask = transmission(origin,direction,blur);
  if (mask<=0.0) return vec3(0.0);
  vec3 up = upright[0].xyz;
  vec3 front = heading[0].xyz;
  mat3 frame = mat3(cross(up,front),up,front);
  vec3 field = textureLod(mirror,frame*direction,clamp(log2(128.0*blur),0.0,5.0)).rgb;
  // Resolve a small catchlight from the bright upper edge of the
  // windscreen. The probe filters it away at the scale of a cornea.
  // Conserve its angular integral as it shrinks below a pixel.
  vec3 lip = mix(screens[0],screens[1],0.846);
  vec3 to_lip = normalize(vec3(lip.x*0.52*side,lip.yz)-origin);
  float radiance = dot(textureLod(mirror,frame*to_lip,2.4).rgb,vec3(0.23,0.65,0.12));
  float width = 0.0038+0.12*blur*blur;
  float edge = exp((dot(direction,to_lip)-1.0)/width)*0.0038/width;
  float level = 0.23+0.77*radiance/(radiance+0.12);
  return mask*vec3(0.71,0.82,0.94)*(field+vec3(18.0,20.0,21.0)*(level*edge));
}
#endif

// The visible globe is a 13.3 mm sphere with a steeper clear cap.
// Follow the ray through the stroma and aqueous humour to the iris.
// Its apparent diameter and the far edge of the pupil now change as
// the driver checks the apex or the camera moves past the side window.
vec3 cornea(vec3 sphere,vec3 ray,vec3 aim,float aa,float shade,float seed,vec3 centre,float seat) {
  const float globe = 13.3;
  const float radius = 8.5;
  const float depth = 5.95;
  const float join_z = (globe*globe-radius*radius+depth*depth)/(2.0*depth);
  vec3 pole = depth*aim;
  vec3 q = sphere-pole;
  float b = dot(q,ray);
  float disc = b*b-dot(q,q)+radius*radius;
  float travel = -b-sqrt(max(0.0,disc));
  vec3 cap = sphere+travel*ray;
  float edge = dot(cap,aim)-join_z;
  float cone = min(min(0.18*disc,edge),-travel*1.6);
  float visible = smoothstep(-aa,aa,cone);

  vec3 normal = sphere/globe;
  vec3 sclera = vec3(0.55,0.49,0.435);
  sclera *= 0.58+0.42*smoothstep(0.0,0.90,dot(normal,aim));
  vec3 colour = sclera;
  if (visible>0.0 && disc>0.0) {
    vec3 n = normalize(cap-pole);
    vec3 inside = refract(ray,n,1.0/1.376);
    // Concentric inner surface, 0.55 mm behind the outer dome.
    float back = radius-0.55;
    float t = -dot(cap-pole,inside);
    vec3 under = cap+inside*(t-sqrt(max(0.0,t*t+back*back-radius*radius)));
    vec3 fluid = refract(inside,normalize(under-pole),1.376/1.336);
    float path = (dot(under,aim)-10.85)/max(0.1,-dot(fluid,aim));
    vec3 hit = under+path*fluid;
    vec3 across = normalize(vec3(aim.z,0,-aim.x));
    vec2 p = vec2(dot(hit,across),dot(hit,cross(aim,across)));
    float r = length(p);
    float fibre = atan(p.y,p.x+0.0001);
    float pupil = smoothstep(sight.w-aa,sight.w+aa,r);
    vec3 hue = mix(vec3(0.118,0.058,0.021),vec3(0.066,0.157,0.145),smoothstep(0.37,0.95,seed));
    float spokes = 0.16*sin(fibre*37.0+r*0.52)+0.13*sin(fibre*62.0-r*0.79);
    hue *= 1.0+spokes*(1.0-smoothstep(0.06,0.42,aa));
    hue *= 1.0-0.80*smoothstep(4.7,5.6,r);
    vec3 iris = mix(vec3(0.003),hue,pupil);
    float white = smoothstep(5.5-aa,6.0+aa,r);
    colour = mix(sclera,iris,visible*(1.0-white));
    normal = normalize(mix(normal,n,visible));
  }
  vec3 sky = reflect(ray,normal);
  vec3 wet = colour*shade;
  float cos_a = clamp(-dot(normal,ray),0.0,1.0);
  float fresnel = 0.025+0.975*pow(1.0-cos_a,5.0);
  #ifdef HELMET_LIGHT
  if (seat != 0.0) {
    float blur = clamp(0.14*aa,0.012,0.21);
    vec3 reflected = catchlight(centre+sphere,sky,seat,blur);
    return wet*(1.0-fresnel)+reflected*(fresnel*2.7);
  }
  #endif
  float window = smoothstep(0.04,0.35,sky.y)*(1.0-smoothstep(0.49,0.74,sky.y))*smoothstep(-0.15,0.54,sky.z);
  return wet+vec3(0.68,0.82,1.0)*(0.08*window);
}

vec3 eyes(vec3 atRest, vec3 direction, float number, float aa, float seat) {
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
  // Measure from the inner wall through the visible socket. Use
  // the apparent thickness of the shield in air. Keep the same
  // subject when the lids meet between glances.
  if (dot(q,q)<64.0 && point.z>76.0) {
    to_eye = sign(point.x)*(length(point-p) + 3.2/1.58)*0.001;
  }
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
    float lidShade = mix(0.09,0.70,smoothstep(0.0,5.2,upper-q.y));
    float duct = mix(0.25,1.0,smoothstep(-13.0,-6.3,q.x));
    float visible = smoothstep(-6.0,7.0,h)*smoothstep(0.0,2.1,-b);
    vec3 ivory = vec3(0.157,0.118,0.096)*lidShade*duct;
    vec3 wet = mix(ivory,cornea(sphere,ray,aim,aa,lidShade*duct,seed,centre,seat),visible);
    // A narrow tear line just inside the lower lid. The pink inner
    // corner disappears as the lids meet.
    wet = mix(wet,vec3(0.31,0.094,0.078)*lidShade,0.68*(1.0-smoothstep(-12.4,-9.2,q.x)));
    wet *= smoothstep(-0.2,2.4,lid+1.1);
    float tear = eyelash(q.y-lower-0.28,0.14,aa)*min(1.0,0.28/aa);
    wet += vec3(0.16,0.17,0.18)*tear*curve;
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
