// In the chassis frame x points to the left, y up and z forwards.
uniform vec3 screens[4]; // half width, height, station at sill and top
uniform vec2 rake;       // side glazing half width at height y
uniform sampler2D reveal;
#ifdef LOW_COST
const ivec3 lattice = ivec3(12,8,8);
#else
const ivec3 lattice = ivec3(24,16,16);
#endif
const vec3 floor_corner = vec3(-0.94,0.34,-0.38);
const vec3 roof_corner = vec3(0.94,1.52,1.15);

mat3 chassis_frame() {
  vec3 up = upright[0].xyz;
  vec3 axis = heading[0].xyz;
  return mat3(cross(up,axis),up,axis);
}

vec3 rake_normal(vec3 sill,vec3 top,float side) {
  return normalize(vec3(0.0,sill.z-top.z,top.y-sill.y))*side;
}

float windscreen(vec3 p,vec3 d,vec3 sill,vec3 top,vec3 normal,float blur) {
  float cosine = dot(normal,d);
  if (cosine < 0.002) return 0.0;
  float t = dot(normal,vec3(0.0,sill.yz)-p)/cosine;
  if (t <= 0.0) return 0.0;
  vec3 hit = p+t*d;
  float k = (hit.y-sill.y)/(top.y-sill.y);
  float inset = mix(sill.x,top.x,k)-abs(hit.x)-0.043;
  float gap = min(k,1.0-k)*distance(top.yz,sill.yz)-0.036;
  return smoothstep(-blur,blur,min(inset,gap));
}

// Trace towards a lamp or the sun. The side mask is the actual
// elevation of the side glass including the small quarter lights.
float transmission(vec3 p,vec3 d,float blur) {
  vec3 front = rake_normal(screens[0],screens[1],1.0);
  vec3 rear = rake_normal(screens[2],screens[3],-1.0);
  float pass = max(windscreen(p,d,screens[0],screens[1],front,blur),
                   windscreen(p,d,screens[2],screens[3],rear,blur));
  vec3 side = vec3(d.x < 0.0 ? -1.0 : 1.0,-rake.y,0.0);
  float denom = dot(d,side);
  if (denom > 0.002 && pass < 1.0) {
    float t = (rake.x-dot(p,side))/denom;
    if (t > 0.0) {
      vec3 hit = p + d*t;
      vec2 uv = vec2((hit.z+2.0)/3.2,hit.y-0.56);
      float lod = log2(188.0*blur);
      pass = max(pass,textureLod(reveal,uv,lod).r);
    }
  }
  return pass;
}
