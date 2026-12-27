#if defined(CAR) && !defined(OUTSIDE)
// Local impact centres and signed radii, normals and seeds, then
// the in-plane part of the incoming motion and elapsed wet time.
uniform int mark_count;
uniform vec4 marks[120];

// A small rim, fingers along the shear direction, and a few grains
// separated from the front of the spreading sheet. The angular sectors
// stay on the panel even as a light or the camera moves past it.
vec2 footprint(vec2 uv, float seed, float shear, float grit, float aa) {
  float d = length(uv);
  float angle = d > 0.0001 ? atan(uv.y,uv.x) : 0.0;
  float sectors = 12.0 + floor(6.0*fract(seed*24.0));
  float ray = (angle/6.2831853+0.5)*sectors + seed*3.0;
  float j = floor(ray);
  float cell = fract(ray)-0.5;
  float direction = hash12(vec2(mod(j,sectors),seed*47.0));
  float pinch = clamp(1.0-2.0*abs(cell),0.0,1.0);
  float reach = 0.038 + direction*direction*(0.4+0.5*shear*max(0.0,uv.x));
  float edge = 0.86 + 0.09*sin(3.0*angle+seed*22.0)
             + 0.08*sin(7.0*angle-seed*48.0) + 0.28*grit;
  float finger = edge + reach*pinch*pinch;
  float field = d-finger;
  float bead = 0.022+0.080*fract(11.0*direction);
  vec2 apart = vec2((cell+0.22*(direction-0.5))*7.5/sectors,
                    d-(edge+reach+0.12+0.58*fract(direction*7.0)));
  float island = length(apart)-bead;
  float cover = 1.0-smoothstep(-aa,aa,field);
  float fine = (1.0-smoothstep(-aa,aa,island))*min(1.0,bead/aa);
  float rim = 1.0-smoothstep(0.0,0.12+aa,abs(field+0.041));
  return vec2(max(cover,fine),rim + 0.68*fine);
}

// Evaluate the wet deposit before body deformation. Reject the
// opposite face and panels beyond the shallow contact patch. The
// height in the third channel is in millimetres for nap().
vec4 splashes(vec3 q, vec3 n, float px, float grit) {
  vec4 sum = vec4(0.0);
  for (int i=0; i<mark_count; ++i) {
    vec4 mark = marks[3*i];
    vec3 delta = q-mark.xyz;
    float r = abs(mark.w);
    if (dot(delta,delta) > 14.0*r*r || px > 1.5*r) continue;
    vec4 face = marks[3*i+1];
    float joined = dot(n,face.xyz);
    float away = abs(dot(delta,face.xyz));
    if (joined <= 0.16 || away > 0.004+0.32*r) continue;
    vec4 strike = marks[3*i+2];
    float age = strike.w;
    bool dirt = mark.w > 0.0;
    float life = dirt ? 18.0+160.0*r : 0.91+19.0*r;
    float fade = 1.0-smoothstep(dirt ? 0.39 : 0.21,1.0,age/life);
    float opacity = fade*smoothstep(0.16,0.72,joined)*(1.0-smoothstep(0.002+0.07*r,0.004+0.32*r,away));
    float flow = length(strike.xyz);
    vec3 reference = abs(face.y)<0.88 ? vec3(0,1,0) : vec3(0,0,1);
    vec3 dir = flow > 0.0002 ? strike.xyz/flow : normalize(cross(face.xyz,reference));
    vec3 side = cross(face.xyz,dir);
    vec2 down = -vec2(dir.y,side.y);
    float seed = face.w;
    float rush = sqrt(clamp(age/(0.019+0.51*r),0.0,1.0));
    float reach = 0.23 + 0.77*rush;
    float aa = clamp(0.64*px/(r*reach),0.014,1.5);
    vec2 p = vec2(dot(delta,dir),dot(delta,side))/r;
    float drain = dirt ? (1.0-exp(-age*0.68)) : smoothstep(0.02,0.76,age);
    vec2 stop = vec2(0.56*flow,0.0)*rush;
    vec2 slip = down*drain*(dirt ? 0.82 : 1.83);
    vec2 uv = (p-stop-0.14*slip)/reach;
    uv.x /= 1.0+0.47*flow;
    vec2 stamp = footprint(uv,seed,flow,grit,aa);
    // A thick leading bead drags out a tapered trail below it on
    // sloping panels. It barely moves on the roof and bonnet.
    vec2 a = p-stop;
    float after = clamp(dot(a,slip)/max(0.0001,dot(slip,slip)),0.0,1.0);
    float radius = mix(0.175,0.07,after)+0.063*smoothstep(0.88,1.0,after);
    float thread = (1.0-smoothstep(radius-aa,radius+aa,length(a-slip*after)))
                 * min(1.0,radius/aa)*drain;
    // A thin muddy edge breaks up under the water and loses
    // pigment. Clumps retain both a darker core and more relief.
    float full = 1.0-smoothstep(0.16,0.96,length(uv)+0.23*grit);
    float grains = smoothstep(-0.49,0.19,grit+0.23*full);
    float coverage = max(stamp.x,thread)*opacity;
    if (dirt) coverage *= mix(0.42+0.56*grains,1.0,full*0.81);
    float rim = (stamp.y + thread)*opacity;
    if (dirt) {
      float light = clamp(0.23+0.24*fract(seed*61.0)+0.51*grit+0.09*(1.0-full),0.0,1.0);
      sum.rg = mix(sum.rg,vec2(1.0,light),coverage);
      sum.b += (0.54+0.78*full+1.23*grit)*coverage + (0.28+0.4*grains)*rim;
      sum.a = mix(sum.a,0.61*(1.0-smoothstep(0.16,4.7,age)),coverage);
    } else {
      float kick = 1.0-smoothstep(0.025,0.18,age);
      sum.b += 0.16*coverage + (0.32+0.92*kick)*rim;
      sum.a = max(sum.a,coverage);
    }
  }
  return sum;
}

// View the flutes through a coat of water. Intersect both the dry and
// bent ray with the same plane behind the wet glass. Using the local
// UV derivatives carries the optical shift around a curved housing.
vec3 lens_shift(vec3 n, vec3 wet, vec3 incident, float height, float path) {
  vec3 ray = refract(incident,n,1.0/1.333);
  vec3 bent = refract(incident,wet,1.0/1.333);
  return (bent/max(0.31,-dot(n,bent)) - ray/max(0.31,-dot(n,ray))) * (path+height*0.001);
}

vec2 lens_uv(vec3 q, vec3 n, vec2 uv, vec3 shift) {
  vec3 u = cross(dFdy(q),n);
  vec3 v = cross(n,dFdx(q));
  float area = dot(dFdx(q),u);
  vec2 step_uv = dFdx(uv)*dot(shift,u) + dFdy(uv)*dot(shift,v);
  return uv + clamp(step_uv*sign(area)/max(1e-10,abs(area)),vec2(-0.2),vec2(0.2));
}
#endif
