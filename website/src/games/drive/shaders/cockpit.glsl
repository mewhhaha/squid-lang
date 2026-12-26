// Final camera pass. Coordinates are in the same design pixels as dash.sq,
// measured from the bottom centre of the glass, with +y pointing up.
uniform vec4 driver; // in seat, steering angle, revs, metres/second
uniform vec3 rear;
uniform vec3 across;
uniform samplerCube mirror;
uniform vec2 out_size;

float inset(vec2 p, vec2 halfSize, float r) {
  vec2 q = abs(p) - halfSize + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}
float edge(float d) { return 1.0 - smoothstep(-0.9, 0.9, d); }
mat2 rotateBy(float a) { return mat2(cos(a), sin(a), -sin(a), cos(a)); }

uniform sampler2D droplets;
uniform float seat;
uniform float wiper; // angle from rain.sq

// The central difference of the summed water heights gives one smooth
// optical surface. The trail is much shallower than the bead pulling it.
vec4 water_lens(vec2 p) {
  vec2 stepBy = 1.0 / vec2(textureSize(droplets,0));
  vec2 st = p * stepBy + vec2(0.5,0.0);
  if (any(greaterThan(abs(st-0.5),vec2(0.499)))) return vec4(0);
  vec2 layer = textureLod(droplets,st,0.0).rg;
  vec2 slope = vec2(
    textureLodOffset(droplets,st,0.0,ivec2(-1,0)).r - textureLodOffset(droplets,st,0.0,ivec2(1,0)).r,
    textureLodOffset(droplets,st,0.0,ivec2(0,-1)).r - textureLodOffset(droplets,st,0.0,ivec2(0,1)).r);
  float cover = smoothstep(0.008,0.104,layer.x);
  return vec4(normalize(vec3(2.84 * slope,1.0)).xy * cover,cover,smoothstep(0.018,0.41,layer.y));
}

// The rubber leaves fine concentric streaks that catch stray light.
float residue(vec2 p,float tip) {
  float r = length(p);
  float sweep = smoothstep(88.0,94.0,r) * (1.0 - smoothstep(tip-4.0,tip+3.0,r));
  vec2 q = rotateBy(wiper)*p;
  float spot = 1.0-smoothstep(12.0,255.0,abs(q.x));
  float reach = step(0.0,q.y)*step(0.0,p.y)*step(p.x,0.27*p.y);
  float line = 0.5 + 0.5*sin(r*4.4+sin(r*0.94));
  return sweep*spot*reach*line;
}

float segment(vec2 p, vec2 a, vec2 b) {
  vec2 d = b - a;
  return length(p-a-d*clamp(dot(p-a,d)/dot(d,d),0.0,1.0));
}

// A rubber insert, steel backing rail and riveted yoke for each blade.
vec3 sweep(vec3 c, vec2 p, float tip) {
  vec2 q = rotateBy(wiper) * p;
  if (abs(q.x)>28.0 || q.y>tip+6.0 || q.y<0.0) return c;
  float mid = 0.5*(tip+88.0);
  vec2 blade = q - vec2(0.0,mid);
  float rubber = inset(blade,vec2(4.0,mid-88.0),2.8);
  float rib = inset(blade-vec2(-1.35,0.0),vec2(1.0,mid-91.0),0.8);
  vec2 end = vec2(12.0,mid-64.0);
  float arm = min(segment(q,vec2(-7.0,-3.0),end)-4.5,segment(q,end,vec2(4.0,mid))-4.4);
  float yoke = min(segment(vec2(q.x,abs(blade.y)),vec2(6.6,0.0),vec2(1.6,132.0))-3.2,
                   inset(blade-vec2(3.0,0.0),vec2(7.5,25.0),3.0));
  vec3 graphite = vec3(0.031,0.034,0.042);
  c = mix(c,graphite + edge(rib)*0.111,edge(rubber));
  float black = min(arm,yoke);
  float ridge = edge(abs(black+1.25)-0.58);
  c = mix(c,graphite*1.77 + ridge*(0.082+0.036*cos(wiper)),edge(black));
  c += (0.25-0.14*edge(length(blade-vec2(5,14))-1.0))*edge(length(blade-vec2(5,14))-2.8);
  return c;
}
