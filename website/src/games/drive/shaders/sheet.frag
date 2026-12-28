in vec3 at;
in vec3 source;
in vec3 flight;
in vec4 lighting;
uniform sampler2D clouds;
uniform samplerCube mirror;
uniform highp sampler2D depths;
layout(location = 0) out vec4 light;

void main() {
  vec3 plane = cross(dFdx(at),dFdy(at));
  float rim = flight.x;
  float age = flight.y / 0.19;
  // Stretch the surface with the parcel of water. Stripes form when
  // the lateral displacement repeats along the path of a tyre. Turn
  // the small eddies relative to the larger ones, and let the rim
  // advance through them as it thins.
  vec2 rel = at.xz + (eye.xz - source.xz);
  vec2 st = source.xz + 0.39*rel;
  st = mat2(0.91,0.42,-0.42,0.91)*st;
  vec2 rake = vec2(0.096*age+0.371,0.388)*rim;
  vec4 pool = texture(clouds,st*0.376+rake*0.318);
  vec2 path = mat2(0.59,-0.81,0.81,0.59)*st+rake;
  vec4 rough = texture(clouds,path*1.17+pool.rb*0.71);
  vec2 stretch = (pool.ar-0.5)*0.81+(rough.rg-0.5)*0.44;
  vec4 vein = texture(clouds,(st+0.59*rake)*3.11+stretch);
  float foam = smoothstep(0.35,0.65,0.25*pool.a+0.39*rough.g+0.36*vein.r);
  float wear = dot(vec3(pool.g,rough.r,vein.b),vec3(0.33,0.37,0.30));
  float fade = 0.44*age+0.35*rim+0.16*(1.0-flight.z);
  float tear = max(0.068,fwidth(wear)*0.77);
  float cover = smoothstep(-tear,tear,wear-fade);
  cover *= smoothstep(0.0,0.23,rim)*(1.0-smoothstep(0.62,1.0,rim));
  cover *= 1.0-smoothstep(0.18,1.0,age);
  if (cover < 0.001) discard;
  float far = length(at);
  vec2 uv = gl_FragCoord.xy * size.zw;
  vec4 q = unlens*vec4(uv*2.0-1.0,textureLod(depths,uv,0.0).r*2.0-1.0,1.0);
  float separation = length(q.xyz/q.w)-far;
  if (separation<=0.0) discard;
  vec3 ray = at/max(0.001,far);
  vec3 n = plane/max(length(plane),1.0e-8);
  n = normalize(n+(rough.rgb-0.5)*0.93+(vein.abg-0.5)*0.89);
  float gloss = 0.02 + 0.98*pow(1.0-abs(dot(ray,n)),5.0);
  vec3 reflection = textureLod(mirror,reflect(ray,n),2.6+foam*2.0).rgb;
  float backlight = pow(max(dot(ray,sun.xyz),0.0),5.0);
  vec3 lit = from_above(vec3(0,1,0))*0.63 + lighting.rgb;
  lit += SUN * lighting.a * (0.12 + 0.57 * backlight);
  vec3 body = lit*vec3(0.83,0.84,0.81)*(0.16+0.63*foam);
  vec3 colour = mix(body,reflection,gloss*(0.72-0.56*foam));
  float alpha = cover * flight.z * (0.19+0.44*foam)*(0.74+0.48*vein.a);
  alpha *= smoothstep(0.0,0.072,separation) * smoothstep(0.40,1.05,far);
  light = vec4(colour,alpha*haze(ray,far));
}
