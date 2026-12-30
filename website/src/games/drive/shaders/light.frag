in vec2 uv;
uniform highp sampler2D depths;
uniform sampler2D tints;
uniform sampler2D faces;
uniform highp sampler2D opens;
uniform float cabin_weight;
uniform sampler2D volume;
uniform sampler2D chart;
uniform sampler2D clouds;
uniform sampler2D drift;
uniform sampler2D car_image;
uniform highp sampler2D car_depth;
uniform mat4 road_views[6];
uniform vec4 footprints[54]; // per car: road normal and four (centre, direction) pairs
uniform vec4 lamp_pair[6]; // inner headlamp offsets, separate stop lens half-size
uniform vec4 light_size[6]; // half width and height of head, tail lenses
uniform sampler2D past;      // the last picture, for reflections of what is on the screen
uniform samplerCube heaven;
uniform samplerCube mirror;
uniform sampler2DArrayShadow shadows;
uniform sampler2DArray shadow_depths;
layout(location = 0) out vec4 light;

const vec2 DISC[12] = vec2[](vec2(-0.326, -0.406), vec2(-0.840, -0.074), vec2(-0.696, 0.457), vec2(-0.203, 0.621),
  vec2(0.962, -0.195), vec2(0.473, -0.480), vec2(0.519, 0.767), vec2(0.185, -0.893), vec2(0.507, 0.064),
  vec2(0.896, 0.412), vec2(-0.322, -0.933), vec2(-0.792, -0.598));

vec3 place(vec2 u, float d) {
  vec4 p = unlens * vec4(u * 2.0 - 1.0, d * 2.0 - 1.0, 1.0);
  return p.xyz / p.w;
}

float penumbra(int ring, vec3 s, float turn) {
  #ifdef LOW_COST
  return texture(shadows, vec4(s.xy, float(ring), s.z));
  #else
  float a = turn * 6.2831853;
  mat2 spin = mat2(cos(a), sin(a), -sin(a), cos(a));
  float metres = reach[ring] * 2.0;
  // The further away what stands in the light, the softer its edge.
  float soft = 1.5 / float(textureSize(shadows, 0).x);
  if (ring < 2) {
    float look = min(0.55 / metres, 0.03);
    float sum = 0.0, hits = 0.0;
    for (int i = 0; i < 8; i++) {
      float d = textureLod(shadow_depths, vec3(s.xy + spin * DISC[i] * look, float(ring)), 0.0).r;
      if (d < s.z) { sum += d; hits += 1.0; }
    }
    if (hits < 0.5) return 1.0;
    float off = (s.z - sum / hits) * 900.0;
    soft = clamp(off * 0.0125 / metres, 1.2 / float(textureSize(shadows, 0).x), look);
  }
  float lit = 0.0;
  for (int i = 0; i < 12; i++) lit += texture(shadows, vec4(s.xy + spin * DISC[i] * soft, float(ring), s.z));
  return lit / 12.0;
  #endif
}

float sunlit(vec3 p, vec3 n, float turn) {
  float distance_to_eye = length(p);
  float shadow = 0.0;
  float remaining = 1.0;
  for (int ring = 0; ring < 3; ring++) {
    if (distance_to_eye > 1.73 * reach[ring]) continue;
    float texel = reach[ring] * 2.0 / float(textureSize(shadows, 0).x);
    vec3 q = p + n * texel * 1.6 + sun.xyz * texel;
    vec3 s = (sun_lens[ring] * vec4(q,1.0)).xyz * 0.5 + 0.5;
    float weight = remaining * sun_coverage(ring, s, distance_to_eye);
    if (weight > 0.001) {
      shadow += weight * (1.0 - penumbra(ring,s,turn));
      remaining -= weight;
      if (remaining < 0.001) break;
    }
  }
  return 1.0 - shadow;
}

float beads(float nh, float a) { float d = nh * nh * (a * a - 1.0) + 1.0; return a * a / (PI * d * d); }
float veil(float nv, float nl, float a) {
  float k = a * 0.5;
  return 0.25 / ((nv * (1.0 - k) + k) * (nl * (1.0 - k) + k));
}
vec3 rim(vec3 f0, float vh) { float f = pow(1.0 - vh, 5.0); return f0 + (1.0 - f0) * f; }
vec3 rim_rough(vec3 f0, float nv, float rough) {
  return f0 + (max(vec3(1.0 - rough), f0) - f0) * pow(1.0 - nv, 5.0);
}
vec2 split(float rough, float nv) {
  vec4 r = rough * vec4(-1.0, -0.0275, -0.572, 0.022) + vec4(1.0, 0.0425, 1.04, -0.04);
  float a = min(r.x * r.x, exp2(-9.28 * nv)) * r.x + r.y;
  return vec2(-1.04, 1.04) * a + r.zw;
}

// What a mirror at p sees in direction d: the screen if it is there, the
// little cube around the car if it is near, and the sky.
vec3 around(vec3 p, vec3 d, float rough) {
  vec3 to = p + eye.xyz - probe_at.xyz;
  // The cube was drawn from the car. Lean the ray so that nearby things line up.
  float ball = 28.0;
  float b = dot(to, d);
  float h = sqrt(max(b * b - dot(to, to) + ball * ball, 0.0));
  float near = 1.0 - smoothstep(12.0, 60.0, length(to));
  vec3 leaned = normalize(mix(d, normalize(to + d * max(h - b, 0.0)), near));
  float level = rough*mood.y;
  vec3 look = leaned;
  if (level<3.0 && dot(to,to)<10.0) look = on_car(mirror,p,d,level,leaned);
  return textureLod(mirror,look,level).rgb;
}
vec4 on_screen(vec3 p, vec3 d, float turn, float rough) {
  #ifdef LOW_COST
  // Use the local reflection probe, including the other cars.
  return vec4(0.0);
  #else
  // What a ray towards the eye would meet has its back to us.
  float away = 1.0 - smoothstep(0.05, 0.40, -dot(d, normalize(p)));
  if (away <= 0.0) return vec4(0.0);
  float far = length(p);
  float step_long = max(0.12, far * 0.03);
  float t = step_long * (0.3 + turn);
  float t0 = 0.0;
  for (int i = 0; i < 26; i++) {
    vec3 q = p + d * t;
    vec4 c = lens_still * vec4(q, 1.0);
    if (c.w <= 0.05) return vec4(0.0);
    vec2 u = c.xy / c.w * 0.5 + 0.5;
    if (any(lessThan(u, vec2(0.0))) || any(greaterThan(u, vec2(1.0)))) return vec4(0.0);
    float z = textureLod(depths, u, 0.0).r;
    vec3 there = place(u, z);
    float behind = length(q) - length(there);
    if (z < 1.0 && behind > 0.0) {
      if (behind < (t - t0) * 1.6 + 0.35) {
        float a = t0, b = t;
        for (int k = 0; k < 5; k++) {
          float m = (a + b) * 0.5;
          vec4 e = lens_still * vec4(p + d * m, 1.0);
          vec2 v = e.xy / e.w * 0.5 + 0.5;
          if (length(p + d * m) > length(place(v, textureLod(depths, v, 0.0).r))) { b = m; u = v; } else a = m;
        }
        // A reflection can hit a moving car. Its motion vector includes
        // both chassis motion and the change in viewpoint.
        vec2 w = u - textureLod(drift,u,0.).xy;
        vec2 rim_by = smoothstep(vec2(0.0), vec2(0.08), w) * (1.0 - smoothstep(vec2(0.92), vec2(1.0), w));
        return vec4(textureLod(past, w, 0.0).rgb, rim_by.x * rim_by.y * away);
      }
    }
    t0 = t;
    t += step_long;
    step_long *= 1.22;
  }
  return vec4(0.0);
  #endif
}

// Scatter the outline of each lens by a distribution of small
// surface slopes. A facet that tilts towards the eye sends light
// twice that angle along the road. Across the road a tilt moves
// the reflection by only 2*cos(view angle). At grazing angles a
// wet stone path therefore resolves into long, narrow highlights.
float reflected_lamp(vec3 toLamp, vec3 ray, vec3 n, float rough, vec2 radius) {
  float t = dot(toLamp, ray);
  float vn = dot(ray,n);
  if (t <= 0.0 || vn <= 0.0 || rough >= 0.57) return 0.0;
  vec3 miss = toLamp - ray * t;
  vec3 across = cross(ray,n);
  float side = dot(miss,across)*inversesqrt(max(dot(across,across),0.0001));
  vec2 error = vec2(side*side,max(0.0,dot(miss,miss)-side*side));
  // Integrate over the emitting area. Squared widths add as the
  // image of the lamp spreads. Conserve its flux in the wider lobe.
  float scatter = t*(0.059 + 2.45*rough*rough);
  vec2 spread = vec2(max(0.10,vn),1.0)*scatter;
  vec2 width2 = radius*radius + spread*spread;
  float image = 1.0 / (1.0 + dot(error,1.0/width2));
  float area = radius.x*radius.y;
  // A small lens radiates more per unit area for a given bulb.
  float flux = sqrt(area*0.013 + 0.00006);
  float core = image*image*flux*inversesqrt(width2.x*width2.y);
  // A second, much wider set of slopes comes from the shallow
  // menisci on the sides of stones and the rippled margins of ruts.
  float margin = 1.20 + 0.56*rough;
  float ripple = t*(0.31+0.40*rough*rough);
  vec2 edge = vec2(0.42*vn,1.0)*ripple;
  vec2 wide = radius*radius + edge*edge;
  float tail = 1.0 / (1.0 + dot(error,1.0/wide));
  float streak = tail*tail*flux*inversesqrt(wide.x*wide.y);
  float fresnel = 0.70 + 3.3*pow(1.0-min(1.0,vn),5.0);
  return (0.74*core + margin*streak)*fresnel*(1.0-smoothstep(0.34,0.57,rough));
}

float rear_light(vec3 toLamp, vec3 n, float behind) {
  float distance2 = dot(toLamp,toLamp) + 0.01;
  float inverse = inversesqrt(distance2);
  float incidence = max(dot(n,toLamp) * inverse,0.0);
  float facing = behind * inverse;
  return (0.17 + 0.83 * facing) * (0.12 + incidence) / (0.53 + distance2);
}

// Unpolarised reflectance of a smooth finish, with and without a
// film of water. Parallel interfaces transmit both polarisations
// separately. ca is the cosine in air, k the index times the cosine.
vec2 interface_power(float ca, float k, float eta) {
  vec2 a = ca*vec2(1.0,eta*eta);
  vec2 r = (a-k)/(a+k);
  return r*r;
}
// The two faces of the smoked polycarbonate are parallel locally.
// Sum round trips inside the shield for each polarisation separately.
// Absorption grows with path length through the 3.2 mm sheet.
vec3 shield_return(float ca,out vec3 pass) {
  const float index = 1.58;
  float k = sqrt(index*index-1.0+ca*ca);
  vec2 r = interface_power(ca,k,index);
  vec3 one_way = pow(vec3(0.78,0.84,0.94),vec3(index/k));
  vec3 cycle = one_way*one_way;
  vec3 s = (1.0-r.x)*(1.0-r.x)/(1.0-cycle*r.x*r.x);
  vec3 p = (1.0-r.y)*(1.0-r.y)/(1.0-cycle*r.y*r.y);
  pass = 0.5*one_way*(s+p);
  return 0.5*(r.x+r.y+cycle*(r.x*s+r.y*p));
}
float polish(float ca, float film) {
  const float resin = 1.51;
  const float water = 1.333;
  float s2 = 1.0-ca*ca;
  float kr = sqrt(resin*resin-s2);
  float kw = sqrt(water*water-s2);
  vec2 dry = interface_power(ca,kr,resin);
  vec2 front = interface_power(ca,kw,water);
  vec2 back = interface_power(kw,kr,resin/water);
  vec2 wet = front + (1.0-front)*(1.0-front)*back/(1.0-front*back);
  return dot(mix(dry,wet,film),vec2(0.5));
}
#ifdef LOW_COST
// The last level of the reflection cube holds the mean radiance of
// each face. Approximate their cosine-weighted projected areas. A face
// straight ahead covers 2*sqrt(2)*atan(1/sqrt(2))/PI of the disc.
// Opposite faces differ by this fraction times the normal component.
vec3 forest_light(vec3 n) {
  const float front = 0.554126;
  const float side = 0.25*(1.0-front);
  vec3 edge = max(vec3(0.0),1.0-(0.25*front/side)*abs(n));
  vec3 both = side*edge*edge;
  vec3 a = both + front*max(n,0.0), b = both + front*max(-n,0.0);
  vec3 c = a.x*textureLod(mirror,vec3( 1,0,0),10.0).rgb
         + b.x*textureLod(mirror,vec3(-1,0,0),10.0).rgb
         + a.y*textureLod(mirror,vec3(0, 1,0),10.0).rgb
         + b.y*textureLod(mirror,vec3(0,-1,0),10.0).rgb
         + a.z*textureLod(mirror,vec3(0,0, 1),10.0).rgb
         + b.z*textureLod(mirror,vec3(0,0,-1),10.0).rgb;
  return c/dot(a+b,vec3(1));
}
#else
flat in mat3x4 sky_linear[2];
flat in mat3x4 sky_curve[2];
flat in vec3 sky_cap[2];

vec3 forest_light(vec3 n,vec3 offset) {
  vec4 a=vec4(1.0,n);
  vec4 b=vec4(n.xyz*n.yzx,n.x*n.x);
  float c=n.y*n.y;
  vec3 local = max(vec3(0.0),a*sky_linear[0]+b*sky_curve[0]+c*sky_cap[0]);
  vec3 slope = a*sky_linear[1]+b*sky_curve[1]+c*sky_cap[1];
  float brightness = max(0.005,dot(local,vec3(0.2126,0.7152,0.0722)));
  // A local, first-order correction. Keep distant rivals from
  // extrapolating through a whole stand of trees.
  float delta = dot(slope,offset)/brightness;
  return local*(1.0+clamp(delta,-0.36,0.36));
}
#endif

// A pair of wide lamps at the line. Broaden the specular lobe by the
// angular radius of a reflector, particularly on wet paint and chrome.
vec3 service_light(vec3 p, vec3 n, vec3 v, vec3 base, vec3 f0, float al, float film) {
  vec3 c = vec3(0.0);
  float nv = max(dot(n,v),0.015);
  for (int i=0;i<2;i++) {
    vec3 reach = work_lights[i].xyz-eye.xyz-p;
    float d2 = dot(reach,reach);
    if (d2 > 600.0) continue;
    vec3 l = reach * inversesqrt(max(d2,0.001));
    float nl = min(1.0,dot(n,l));
    if (nl <= 0.0) continue;
    float gate = flood_light(shadows,p+n*0.026,i);
    if (gate < 0.001) continue;
    vec3 h = normalize(v+l);
    float nh = clamp(dot(n,h),0.0,1.0), vh = clamp(dot(v,h),0.0,1.0);
    float span = 0.17 * inversesqrt(1.0+d2);
    float a = min(1.0,al+span);
    vec3 energy_out = rim(f0,vh);
    vec3 colour = base;
    if (film >= 0.0) {
      energy_out = vec3(polish(vh,film));
      colour *= 1.0-polish(nl,film);
    }
    vec3 spec = energy_out * beads(nh,a) * veil(nv,nl,a);
    vec3 energy = work_colour(i) * (gate * work_lights[i].w / (1.0+d2));
    c += nl * energy * (colour/PI + min(spec,vec3(48.0)));
  }
  return c;
}
// Evaluate the nearest tyre in its own steering plane. The belt lies
// flat at the contact patch. The rounded shoulders screen a wider part
// of the sky further up, even as the tyre starts to lift off the road.
float tyre_light(int car, vec3 point, float side, float along) {
  int first = car * 9;
  int wheel = (along > 0.0 ? 0 : 2) + (side > 0.0 ? 0 : 1);
  int k = first + 1 + 2 * wheel;
  vec4 centre = footprints[k];
  vec3 delta = point - centre.xyz;
  float d2 = dot(delta,delta);
  if (d2 >= 0.25) return 1.0;
  vec3 road = footprints[first].xyz;
  float above = dot(road,delta);
  if (above >= 0.09) return 1.0;
  vec4 axle = footprints[k+1];
  vec3 across = normalize(cross(road,axle.xyz));
  vec2 offset = vec2(dot(delta,across),dot(delta,cross(across,road)));
  vec2 extent = vec2(centre.w,axle.w);
  float gap = max(-above,0.0);
  float sole = blockage(offset,extent,gap+0.013);
  float shoulder = blockage(offset,vec2(extent.x+0.021,0.18),gap+0.074);
  float fade = (1.0-smoothstep(0.012,0.09,above)) * (1.0-smoothstep(0.12,0.25,d2));
  return 1.0 - fade * (0.945*sole + 0.73*shoulder*(1.0-sole));
}

// Resolve the incident direction at each lamp separately. A corrugated
// wet surface can return the left highlight even on the right of centre.
vec3 head_radiance(vec3 bulb, vec3 n, vec3 v, vec3 base, float alpha, float area, float film) {
  vec3 l = bulb * inversesqrt(max(0.0001,dot(bulb,bulb)));
  vec3 h = l + v;
  float nl = max(0.0,dot(n,l));
  float nh = clamp(dot(n,h)*inversesqrt(max(0.0001,dot(h,h))),0.0,1.0);
  if (film >= 0.0) {
    // At short range each headlamp fills an appreciable solid angle.
    // The bisector moves through half the angle of the incoming ray.
    float variance = 0.25*area/max(dot(bulb,bulb),0.001);
    float a = clamp(sqrt(alpha*alpha+variance),0.012,1.0);
    float vh = sqrt(clamp(dot(h,h)*0.25,0.0,1.0));
    float nv = clamp(dot(n,v),0.01,1.0);
    float spec = polish(vh,film)*beads(nh,a)*veil(nv,nl,a);
    return nl*(base*((1.0-polish(min(nl,1.0),film))/PI) + min(12.0,spec));
  }
  float spec = min(0.65, beads(nh,alpha)*0.018);
  return (0.12+nl)*base + nl*spec;
}
// Roadside glass beads return more light towards the source than
// towards an off-axis eye. Use the actual angle to each lamp. The
// chord length is stable even when both directions are nearly equal.
float return_gain(vec3 lamp, vec3 n, vec3 eyeRay) {
  vec3 incoming = lamp*inversesqrt(max(dot(lamp,lamp),1.e-6));
  float entry = max(dot(n,incoming),0.0);
  vec3 delta = incoming-eyeRay;
  float separation = dot(delta,delta);
  // A small hot core inside a softer return. Finite lamp area
  // broadens the core near a post. The normalised peak falls too.
  float radius2 = 0.0064/max(dot(lamp,lamp),0.001);
  float core = 1.0/(1.0 + 7600.0*(separation+radius2));
  float skirt = 1.0/(1.0 + 480.0*(separation+radius2));
  return entry*smoothstep(0.08,0.83,entry)*(107.0*core*core + 34.0*skirt*skirt);
}
#ifndef LOW_COST
// Cosine integral along a great circle, divided by 2 pi. A (3,2)
// rational interpolant of acos(x)/(2 pi sqrt(1-x*x)) at six Chebyshev
// nodes in [0,1]. Use the cross product for sin near opposite corners.
float lamp_arc(vec3 a, vec3 b) {
  float c = dot(a,b);
  float x = min(1.0,abs(c));
  vec3 arc = cross(a,b);
  float k = (0.249999976+x*(0.172999670+x*(0.008717613-0.000503632*x)))
          / (1.0+x*(1.32861142+0.380783748*x));
  if (c < 0.0) k = 0.5*inversesqrt(max(dot(arc,arc),1.e-20))-k;
  return arc.z*k;
}

void lamp_vertex(vec3 point, inout vec3 first, inout vec3 last, inout float sum) {
  vec3 d = point*inversesqrt(max(dot(point,point),1.e-20));
  if (first.z == 0.0) first = d;
  else sum += lamp_arc(last,d);
  last = d;
}

// Integrate a projected rectangle. Clip its edges against the panel
// before normalising them. Keep only the start and end of the chain.
float lamp_patch(vec4 c, vec4 dx, vec4 dy) {
  float span = abs(dx.w)+abs(dy.w);
  if (c.w <= -span) return 0.0;
  if (c.w >= span) {
    vec3 a = normalize(c.xyz-dx.xyz-dy.xyz);
    vec3 b = normalize(c.xyz+dx.xyz-dy.xyz);
    vec3 d = normalize(c.xyz-dx.xyz+dy.xyz);
    vec3 e = normalize(c.xyz+dx.xyz+dy.xyz);
    return abs(lamp_arc(a,b)+lamp_arc(b,e)+lamp_arc(e,d)+lamp_arc(d,a));
  }
  vec3 first = vec3(0.0), last = vec3(0.0);
  float sum = 0.0;
  vec4 a = c-dx-dy;
  for (int j=0; j<4; j++) {
    vec4 b = j==0 ? c+dx-dy : j==1 ? c+dx+dy : j==2 ? c-dx+dy : c-dx-dy;
    if (a.w >= 0.0) lamp_vertex(a.xyz,first,last,sum);
    if ((a.w < 0.0) != (b.w < 0.0))
      lamp_vertex(mix(a.xyz,b.xyz,a.w/(a.w-b.w)),first,last,sum);
    a = b;
  }
  return abs(sum+lamp_arc(last,first));
}

// Map the GGX slope distribution into a cosine lobe about the
// reflected eye. At the specular direction the ray turns twice as
// fast as the half vector in the plane of incidence, and 2 N.V across
// that plane. This local approximation needs no table for glossy paint.
float lacquer_lamp(vec3 src, vec3 dx, vec3 dy, vec3 n, vec3 ray, float alpha, float nv) {
  float t = dot(src,ray);
  float nearEdge = t-abs(dot(ray,dx))-abs(dot(ray,dy));
  if (nearEdge <= 0.0) return 0.0;
  float radius = sqrt(dot(dx,dx)+dot(dy,dy));
  vec3 miss = src-ray*t;
  float outer = radius+16.0*alpha*t;
  if (dot(miss,miss) >= outer*outer) return 0.0;
  vec3 side = cross(n,ray);
  if (dot(side,side) < 1.e-6)
    side = cross(abs(ray.y)<0.99 ? vec3(0,1,0) : vec3(1,0,0),ray);
  side = normalize(side);
  vec3 plane = cross(ray,side);
  float k = min(3.0,alpha*sqrt(max(0.0,1.0-nv*nv))/nv);
  k *= smoothstep(0.018,0.154,k);
  float width = 1.0+k*(min(0.48,2.4*k)+0.38*k);
  float height = 0.43+0.57*inversesqrt(1.0+2.0*k*k);
  float centre = k*inversesqrt(0.85+0.52*k*k);
  float skew = k*min(1.98,1.15+1.65*k);
  float energy = 1.0-0.184*k*inversesqrt(1.0+0.80*k*k);
  mat3 frame = transpose(mat3((plane-ray*(centre*2.0*alpha))*(nv*width),side/height,
                              (ray*(2.0*alpha)+plane*skew)*nv));
  vec4 c = vec4(frame*src,dot(src,n));
  vec4 x = vec4(frame*dx,dot(dx,n));
  vec4 y = vec4(frame*dy,dot(dy,n));
  float inner = radius+10.0*alpha*t;
  float fade = 1.0-smoothstep(inner*inner,outer*outer,dot(miss,miss));
  return smoothstep(0.0,0.07,nearEdge)*fade*energy*lamp_patch(c,x,y);
}
#endif

// Two dipped halogen beams, the warm kick off the tail lenses and
// the penumbra underneath each car. p is relative to the camera.
vec3 rally_lights(vec3 p, vec3 n, vec3 v, vec3 base, float rough, float film, float foil, inout float contact) {
  vec3 lit = vec3(0.0);
  vec3 ray = reflect(-v,n);
  for (int i = 0; i < 6; i++) {
    vec3 to = p + (eye.xyz - cars[i].xyz);
    float d2 = dot(to,to);
    if (d2 > 4900.0 || (i != 0 && d2 > 1200.0)) continue;
    vec3 axis = heading[i].xyz;
    vec3 up = upright[i].xyz;
    vec3 left = cross(up,axis);
    float side = dot(to, left);
    float along = dot(to, axis);
    float height = dot(to, up);
    float nose = heading[i].w;
    if (d2 < 13.0 && height < 0.2) {
      contact *= floor_light(side,along,height,upright[i].w,nose);
      contact *= tyre_light(i,to,side,along);
    }
    vec2 beam = beam_space(i,side,along);
    float z = beam.y;
    if (z > 0.0) {
      float y = height - lamps[i].y;
      float skirt = beam_clear(shadows,p+n*0.025,i) * smoothstep(0.0,0.22,z);
      if (skirt <= 0.0001) continue;
      float reach = lens_offset(i);
      float spread = dipped_spread(z);
      float cone = dipped_limit(y,z);
      vec2 lobes = beam_lobes(beam.x,reach,spread);
      vec3 centre = axis*(0.5*(mounts[i].x+mounts[i].y)-along) - left*side - up*y;
      vec3 split = left*lamps[i].x + axis*(0.5*(mounts[i].x-mounts[i].y));
      vec3 a = centre + split, b = centre - split;
      if (film < 0.0 && height < 0.36 && z < 22.0 && rough < 0.57 && ray.y > -0.02) {
        vec2 spot = vec2(reflected_lamp(a,ray,n,rough,light_size[i].xy),
                         reflected_lamp(b,ray,n,rough,light_size[i].xy));
        // Resolve both reflected discs in wet gravel. They share
        // the flux of one side and sit at different depths.
        vec2 pair = lamp_pair[i].xy;
        if (pair.x > 0.0) {
          vec3 insideA = a - left*pair.x + axis*pair.y;
          vec3 insideB = b + left*pair.x + axis*pair.y;
          vec2 inner = vec2(reflected_lamp(insideA,ray,n,rough,light_size[i].xy),
                            reflected_lamp(insideB,ray,n,rough,light_size[i].xy));
          spot = 0.5*(spot + inner);
        }
        float closeRange = (1.0-smoothstep(18.0,22.0,z)) * (1.0-smoothstep(0.25,0.36,height));
        float glow = dot(spot,vec2(1.12)+5.2*cone*lobes) * closeRange * smoothstep(-0.02,0.02,ray.y);
        lit += vec3(1.0,0.74,0.43) * (glow * skirt);
      }
      cone *= skirt;
      if (cone < 0.0001) continue;
      vec2 power = dipped_flux(vec3(beam.x,y,z),reach,spread,lobes);
      cone *= dipped_range(i,z);
      float alpha = max(film >= 0.0 ? 0.012 : 0.22,rough * rough);
      float area = light_size[i].x*light_size[i].y;
      vec3 radiance = power.x * head_radiance(a,n,v,base,alpha,area,film)
                 + power.y * head_radiance(b,n,v,base,alpha,area,film);
      if (foil > 0.0) {
        vec2 gain = vec2(return_gain(a,n,v),return_gain(b,n,v));
        // The return remains bright at distance. Ease it away
        // before the headlight pass stops at seventy metres.
        float reachFade = 1.0-smoothstep(2500.0,4900.0,d2);
        radiance += base*(foil*reachFade*dot(power,gain));
      }
      lit += vec3(1.0,0.78,0.49) * cone * radiance;
    } else if (along < -tail_reach(i) && height < 1.65 && d2 < 75.0) {
      // Resolve each source at its own position. Shared cups add
      // both filaments there. A separate stop cup stays below the
      // running light even while the driver eases off the pedal.
      float stop = cars[i].w;
      float flux = reversing[i].w;
      vec4 lower = stop_lens[i];
      bool stacked = lower.x > 0.0;
      int redCount = stacked && stop > 0.0001 ? 4 : 2;
      int count = redCount + (flux > 0.0001 ? 2 : 0);
      float reach = (1.0-smoothstep(16.0,75.0,d2))*(1.0-smoothstep(1.05,1.65,height));
      float road = smoothstep(0.25,0.58,n.y)*(1.0-smoothstep(0.30,0.42,height));
      for (int j=0; j<count; j++) {
        int sideIndex = j & 1;
        bool white = j >= redCount;
        bool brake = !white && j >= 2;
        if (white && sideIndex == 0 && reversing[i].x < 0.0) continue;
        vec4 lens = brake ? lower : vec4(mounts[i].zw,lamps[i].zw);
        vec3 source = white ? clear_source(i,sideIndex)
                            : vec3(sideIndex == 0 ? lens.z : -lens.z,lens.w,-lens[sideIndex]);
        vec3 delta = source - vec3(side,height,along);
        if (delta.z <= 0.0) continue;
        vec3 src = left*delta.x + up*delta.y + axis*delta.z;
        float cut = reach*smoothstep(0.0,white ? 0.26 : 0.24,delta.z);
        vec2 radius = white ? clear_lens[i].zw : brake ? lamp_pair[i].zw : light_size[i].zw;
        float tail = brake ? 0.0 : 1.0;
        float pedal = !stacked || brake ? stop : 0.0;
        vec3 reverse = white ? reverse_colour(flux)*flux : vec3(0.0);
        vec3 power = white ? reverse*3.15 : vec3(1.0,0.025,0.004)*(0.32*tail+1.70*pedal);
        lit += power*(base+0.017)*(cut*rear_light(src,n,delta.z));
        #ifndef LOW_COST
        if (film >= 0.0) {
          if (rough < 0.36) {
            float nv = clamp(dot(n,ray),0.02,1.0);
            float shape = lacquer_lamp(src,left*radius.x,up*radius.y,n,ray,max(0.012,rough*rough),nv);
            vec3 radiance = white ? reverse*3.85 : vec3(1.0,0.008,0.005)*(0.39*tail+1.79*pedal);
            lit += radiance*(cut*shape*polish(nv,film)*(1.0-smoothstep(0.20,0.36,rough)));
          }
          continue;
        }
        #endif
        if (road > 0.0 && rough < 0.57) {
          float spot = reflected_lamp(src,ray,n,rough,radius);
          vec3 colour = white ? reverse*11.5 : vec3(1.0,0.018,0.004)*(1.65*tail+6.40*pedal);
          lit += colour*(cut*road*spot);
        }
      }
    }
  }
  return lit;
}

// Sample the image from the reflected eye for each vehicle. In calm
// water a ray and the virtual eye line up exactly. On a bank or a wave,
// first look at the plane through the car's centre, then move the hit
// along the ray to the actual depth of the visible panel or tyre.
vec3 in_pool(vec3 p, vec3 ray, float rough, vec3 background) {
  // Keep the next vehicle behind a partly covered reflection. A
  // single nearest-hit test would erase it across the whole filter.
  float nearest = 28.0, second = 28.0;
  vec4 front = vec4(0.0), back = vec4(0.0);
  for (int i=0; i<6; i++) {
    vec3 to = cars[i].xyz-eye.xyz-p + vec3(0,0.66,0);
    float along = dot(to,ray);
    if (along < -2.72 || along > second + 2.72 || dot(to,to)-along*along > 7.4) continue;
    mat4 view = road_views[i];
    vec4 step_ray = view * vec4(ray,0);
    if (step_ray.w <= 0.1) continue;
    vec4 start = view * vec4(p,1);
    float centre = (view * vec4(to,0)).w / step_ray.w;
    // The first sample aims at the near side of the car. A ray
    // through the rear window travels farther than one at the door.
    float extent = 0.62 + 0.47 * (heading[i].w-0.8)*abs(dot(ray,heading[i].xyz));
    float t = max(0.0,centre-extent);
    vec4 aim = start + step_ray*t;
    vec2 local = aim.xy/max(aim.w,0.01);
    if (max(abs(local.x),abs(local.y)) > 1.0) continue;
    vec2 tile = vec2(i%3,i/3)+0.5;
    vec2 st = (tile+0.5*local)/vec2(3.0,2.0);
    float d = textureLod(car_depth,st,0.).x;
    float depth = 6.4/(64.0-d*63.9);
    float hit = d<1.0 ? (depth-start.w)/step_ray.w : t;
    if (hit < -0.10 || hit > second) continue;
    // Depth samples cover whole texels. Keep the filtered colour
    // and coverage at the rim even if the nearest depth missed it.
    vec4 point = start + step_ray*max(hit,0.0);
    vec2 aimed = point.xy/max(point.w,0.01);
    if (max(abs(aimed.x),abs(aimed.y)) > 0.99) continue;
    float blur = min(3.5,log2(2.0 + 146.0 * rough*rough * clamp(hit,0.0,6.0)));
    vec4 sample_car = textureLod(car_image,st,blur);
    vec2 at_depth = (tile+0.5*aimed)/vec2(3.0,2.0);
    vec4 adjusted = textureLod(car_image,at_depth,blur);
    sample_car = mix(sample_car,adjusted,smoothstep(0.27,0.99,sample_car.a));
    float fade = 1.0 - smoothstep(25.0,36.0,distance(eye.xyz,cars[i].xyz));
    fade *= (1.0 - smoothstep(0.13,0.29,rough)) * smoothstep(-0.10,0.0,hit);
    if (sample_car.a * fade < 0.003) continue;
    if (hit < nearest) {
      back = front;
      second = nearest;
      front = sample_car * fade;
      nearest = hit;
    } else {
      back = sample_car * fade;
      second = hit;
    }
  }
  return front.rgb + (1.0-front.a)*(back.rgb + (1.0-back.a)*background);
}
// The air and sky visibility passes use the same half-resolution
// sample positions. Reuse the range in the visibility buffer to keep
// light from behind a trunk or an arch off its nearer side.
vec4 atmosphere(float far, out float open) {
  ivec2 span = textureSize(opens,0);
  vec2 at = uv*vec2(span)-0.5;
  ivec2 centre = ivec2(floor(at+0.5));
  float sum = 0.0, total = 0.0, vis = 0.0;
  float contact = 0.0, support = 0.0;
  vec2 sample_cell = (uv*size.xy-1.5+mod(size.xy,2.0))*0.5;
  vec4 v = vec4(0.0);
  for (int i = 0; i < 9; i++) {
    ivec2 cell = clamp(centre + ivec2(i%3-1,i/3-1),ivec2(0),span-1);
    vec3 sample_at = texelFetch(opens,cell,0).rgb;
    float dist = sample_at.g;
    float error = abs(dist-far) / far;
    float weight = 1.0 / (0.002 + error);
    vis += sample_at.r * weight;
    sum += weight;
    vec2 offset = at - vec2(cell);
    #ifndef LOW_COST
    // Keep fine shadows on the receiving panel. Crossing a cap
    // or the edge of a wing should not darken the upper face.
    if (far < 16.0) {
      vec2 delta = sample_cell-vec2(cell);
      float diff = (dist-far)/(0.00044+far*0.00115);
      float local = 1.0 / ((1.0+dot(delta,delta))*(1.0+diff*diff));
      contact += (1.0-sample_at.b)*local;
      support += local;
    }
    #endif
    float difference = abs(min(dist,190.0)-min(far,190.0))/min(far,190.0);
    float g = 1.0/((0.42+dot(offset,offset)) * (0.003+difference*difference));
    vec4 air = texelFetch(volume,cell,0);
    // If even the closest sample lies far behind a narrow foreground
    // object, apply only the fraction along the shorter view ray.
    float section = clamp(far/clamp(dist,0.01,190.0),0.0,1.0);
    v += mix(vec4(0,0,0,1),air,section)*g;
    total += g;
  }
  open = vis / sum;
  #ifndef LOW_COST
  open *= 1.0 - contact/max(1.65,support);
  #endif
  return v / total;
}

void main() {
  float depth = textureLod(depths, uv, 0.0).r;
  vec3 p = place(uv, depth);
  vec3 d = normalize(p);
  float far = depth >= 1.0 ? 60000.0 : length(p);
  float open;
  vec4 air = atmosphere(far,open);
  if (depth >= 1.0) {
    vec3 c = under_clouds(textureLod(heaven, d, 0.0).rgb, d);
    c = stratus(c, c, d, far, clouds);
    float s = dot(d, sun.xyz);
    c += SUN * 1.7 * smoothstep(0.999955, 0.99997, s) * smoothstep(0.0, 1.0, 3.0 / (1.0 + dot(c, vec3(0.33))));
    light = vec4(c*air.a + air.rgb, 1.0);
    return;
  }
  vec4 a = textureLod(tints, uv, 0.0);
  vec4 b = textureLod(faces, uv, 0.0);
  vec3 tint = a.rgb * a.rgb;
  vec3 n = unfold(b.xy);
  float rough = clamp(b.z, 0.02, 1.0);
  bool crew = b.w < -1.0;
  float stuff = crew ? -2.0-b.w : b.w;
  // Inside the nearest car a returning ray can meet the trim, a
  // window or a live instrument. See helmet_light and dial_colour.
  bool helmet = crew && stuff >= 10.0;
  bool visor = helmet && (stuff < 12.0 || stuff >= 14.0);
  bool dial = helmet && stuff >= 14.0;
  float glass = clamp(stuff-(visor ? 10.0 : 12.0),0.0,1.0);
  vec3 display = vec3(0.0);
  if (dial) {
    float bits = (stuff-14.0)*64.0;
    vec3 lcd = vec3(floor(bits/32.0)/31.0,a.a,mod(bits,32.0)/31.0);
    display = lcd*lcd*6.8;
    a.a = 0.76;
  }
  if (helmet) stuff = visor ? 0.0 : 3.0;
  vec3 w = p + eye.xyz;
  vec3 sunshine = direct_at(w);
  vec3 v = -d;
  float turn = scatter(gl_FragCoord.xy, sun.w);
  open *= a.a;

  if (stuff > 3.5 && stuff < 4.5) {
    float peak = min(b.z, 0.98 * 40.0);
    vec3 emitted = tint * (1.0 + peak);
    if (stuff > 4.1) {
      // The glass reflects the forest and the lamps in the service
      // park. Light that escapes the lens loses the same fraction.
      float film = clamp((stuff-4.125)*4.0,0.0,1.0);
      float surface = polish(clamp(dot(n,v),0.02,1.0),film);
      float frost = mix(0.09,0.063,film);
      emitted = mix(emitted,around(p,reflect(d,n),frost),surface);
      if (work_target.w > 0.5 && far < 50.0)
        emitted += service_light(p,n,v,vec3(0.0),vec3(0.041),frost*frost,film);
    }
    light = vec4(emitted + vec3(0.02), 1.0);
  } else {
    bool leaf = stuff > 1.5 && stuff < 2.5;
    bool lacquer = stuff > 2.5 && stuff < 3.5;
    bool wet = stuff > 4.5 && stuff < 5.5;
    float metal = stuff <= 1.01 ? stuff : 0.0;
    vec3 f0 = mix(vec3(0.04), tint, metal);
    if (wet) f0 = vec3(0.02);
    vec3 base = tint * (1.0 - metal);
    float film = -1.0;
    float nv = clamp(dot(n, v), 0.02, 1.0);
    float transmission = 1.0;
    vec3 shield = vec3(0.0);
    if (visor) {
      vec3 pass;
      shield = shield_return(nv,pass);
      base *= pass;
      f0 = vec3(0.078,0.082,0.090);
    }
    // The swatch is the dry diffuse return under an even sky,
    // before outgoing Fresnel loss. Summing successive trips
    // through the resin gives rho / (n²*(1-rho) + T*rho) for pigment
    // albedo rho. Solve for rho using the dry swatch and substitute
    // back with the new, cosine-weighted mean transmission T.
    if (lacquer) {
      film = clamp((stuff-3.0)/0.375,0.0,1.0);
      const float dry = 0.906755;
      transmission = mix(dry,0.929818,film);
      vec3 escape = dry*(1.0-tint)+transmission*tint;
      base = tint*(1.0-polish(nv,film))/escape;
    }
    float nl = dot(n, sun.xyz);
    vec3 h = normalize(v + sun.xyz);
    float nh = clamp(dot(n, h), 0.0, 1.0), vh = clamp(dot(v, h), 0.0, 1.0);

    // Is the sun behind a hill, and is anything nearer in its way?
    vec2 key = terrain_uv(w.xz);
    float hill = 1.0;
    if (all(lessThan(abs(key - 0.5), vec2(0.49)))) hill = smoothstep(-5.0, 0.4, w.y - textureLod(chart, key, 0.0).g);
    float lit = hill;
    if (hill > 0.01 && (nl > 0.0 || leaf)) lit *= sunlit(p, leaf ? sun.xyz : n, turn);

    vec3 c = vec3(0.0);
    float al = max(rough * rough, 0.002);
    vec3 shine = rim(f0, vh) * beads(nh, max(al, 0.012)) * veil(nv, max(nl, 0.01), al);
    if (lacquer) {
      float a = max(al,0.007);
      float gloss = polish(vh,film)*beads(nh,a)*veil(nv,max(nl,0.01),a);
      float pass = 1.0-polish(clamp(nl,0.0,1.0),film);
      c += sunshine*lit*max(nl,0.0)*(base*(pass/PI) + min(gloss,160.0));
    } else if (leaf) {
      // Leaves are lit from behind as well as from the front.
      float wrap = clamp((nl + 0.45) / 1.45, 0.0, 1.0);
      float thin = 1.0 + 1.9 * (stuff-2.0);
      float glow_through = thin*(pow(clamp(dot(d, sun.xyz), 0.0, 1.0), 3.0)*1.5+0.22);
      c += sunshine * lit * (base / PI * wrap * 2.6 + base * vec3(1.25, 1.2, 0.45) * glow_through * 0.62 * a.a + shine * max(nl, 0.0) * 0.4);
    } else {
      c += sunshine * lit * max(nl, 0.0) * (base * 0.46 + min(shine, vec3(60.0)));
    }

    // Everything else that shines on it.
    vec3 sky = from_above(n) * 0.92;
    if (lacquer && !crew) {
      // Only the nearby car shares the probe's canopy.
      float woods = 1.0-smoothstep(2.4,15.0,distance(w,probe_at.xyz));
#ifdef LOW_COST
      sky = mix(sky,forest_light(n),0.53*woods);
#else
      vec3 offset = w-probe_at;
      vec3 here = offset*min(1.0,2.4/max(length(offset),0.01));
      sky = mix(sky,forest_light(n,here),woods);
#endif
    }
    float cabin = crew ? cabin_weight : 0.0;
    if (crew) {
      mat3 to_car = transpose(chassis_frame());
      vec3 point = to_car*(w-cars[0].xyz);
      vec3 arriving = admitted(point,to_car*n);
      // Lift the cabin midtones as in the driver's view. From
      // outside a second sheet of tinted glass covers the subject.
      vec3 direct = 1.75*cabin_light(n,arriving);
      // The body and roof have already masked the transmitted
      // light. Reduce their contribution to screen-space occlusion.
      sky = mix(sky,direct,cabin);
      open = mix(open,mix(open,a.a,0.65),cabin);
      if (rough > 0.32) {
        float nap = (1.0-nv)*(1.0-nv);
        c += cabin*nap*arriving*(0.092+0.29*base);
      }
    }
    c += base * sky * (open*transmission);
    vec3 r = reflect(d, n);
    float shut = clamp(pow(nv + open, exp2(-16.0 * rough - 1.0)) - 1.0 + open, 0.0, 1.0);
    vec2 ab = split(rough, nv);
    vec3 seen = leaf ? sky * 0.4 : around(p, r, rough);
    if (!leaf && sun.w > 1.0 && rough < 0.42 && far < 160.0) {
      vec4 near = on_screen(p + n * 0.02 * (1.0 + far * 0.05), normalize(r + (vec3(hash12(gl_FragCoord.xy + turn), turn, hash12(gl_FragCoord.yx - turn)) - 0.5) * rough * 0.35), turn, rough);
      seen = mix(seen, near.rgb, near.a * (1.0 - smoothstep(0.30, 0.42, rough)));
    }
    if (helmet) {
      // The visor is inside the car. A ray which misses all the
      // panes sees a dark lining illuminated by the cabin field.
      vec3 trim = vec3(0.034,0.040,0.052)*sky;
      vec3 inside = dial ? display : mix(trim,seen*vec3(0.71,0.79,0.86),glass);
      seen = mix(seen,inside,cabin);
    }
    if (wet && rough < 0.29 && far < 45.0) seen = in_pool(p,r,rough,seen);
    vec3 reflection = f0 * ab.x + ab.y;
    if (lacquer) reflection = vec3(polish(nv,film)*(ab.x+ab.y));
    if (visor) reflection = shield*(ab.x+ab.y);
    c += seen * reflection * shut;
    if (far < 100.0) {
      float contact = 1.0;
      // The window field includes diffuse lamp light. Retain the
      // narrow specular glints on the visor and harness buckles.
      vec3 diffuse = base*(1.0-cabin);
      vec3 beams = rally_lights(p, n, v, diffuse, rough, film, stuff < 8.0 ? max(0.0,stuff-6.0) : 0.0, contact);
      if (work_target.w > 0.5) beams += service_light(p,n,v,diffuse,f0,al,film) * (1.0-smoothstep(52.0,71.0,distance(eye.xyz,work_target.xyz)));
      c = c * mix(contact,1.0,cabin) + beams * mix(0.6, 1.0, open) * (1.0-0.24*cabin);
    }
    if (stuff >= 8.0) c += base * plate_light(stuff);
    light = vec4(c, 1.0);
  }
  // Apply extinction at the depth of this pixel. Interpolating it
  // from the half-resolution shaft pass draws a dark line where
  // foreground geometry crosses a bright sky.
  float through = haze(d, far);
  vec3 fog = valley_colour(d,far,heaven);
  light.rgb = ridge_light(light.rgb, fog, through, d, far, heaven, clouds);
  light.rgb = light.rgb*air.a + air.rgb;
  if (any(isnan(light.rgb))) light.rgb = vec3(0.0);
  light.rgb = min(light.rgb, vec3(900.0));
}
