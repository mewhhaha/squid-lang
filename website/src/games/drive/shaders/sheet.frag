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
  // Follow the ejected water. Eddies stretch out as the thin sheet
  // tears, leaving the spray and free drops to travel further.
  vec2 st = source.xz + vec2(0.315,-0.227)*rim;
  vec3 rough = texture(clouds,st*1.29).rgb;
  vec2 vein = texture(clouds,st*4.77 + rough.bg*0.19).ba;
  float wear = 0.59*rough.r+0.41*vein.r;
  float edge = 0.52*age + 0.51*rim + 0.22*(1.0-flight.z) - wear;
  float cover = 1.0-smoothstep(-0.15,0.27,edge);
  cover *= smoothstep(0.0,0.15,rim)*(1.0-smoothstep(0.69,1.0,rim));
  cover *= 1.0-smoothstep(0.24,1.0,age);
  if (cover < 0.001) discard;
  float far = length(at);
  vec2 uv = gl_FragCoord.xy * size.zw;
  vec4 q = unlens*vec4(uv*2.0-1.0,textureLod(depths,uv,0.0).r*2.0-1.0,1.0);
  float separation = length(q.xyz/q.w)-far;
  if (separation<=0.0) discard;
  vec3 ray = at/max(0.001,far);
  float foam = smoothstep(0.27,0.82,0.54*vein.y+0.46*rough.g);
  vec3 n = plane/max(length(plane),1.0e-8);
  n = normalize(n + (rough-0.5)*0.82 + (vein.yxy-0.5)*0.33);
  float gloss = 0.02 + 0.98*pow(1.0-abs(dot(ray,n)),5.0);
  vec3 reflection = textureLod(mirror,reflect(ray,n),1.7+foam*2.0).rgb;
  float backlight = pow(max(dot(ray,sun.xyz),0.0),5.0);
  vec3 lit = from_above(vec3(0,1,0))*0.73 + lighting.rgb;
  lit += SUN * lighting.a * (0.12 + 0.57 * backlight);
  vec3 body = lit*vec3(0.73,0.77,0.78)*(0.26+0.84*foam);
  vec3 colour = mix(body,reflection,gloss*(1.0-0.58*foam));
  float alpha = cover * flight.z * (0.42+0.39*foam);
  alpha *= smoothstep(0.0,0.082,separation) * smoothstep(0.40,1.05,far);
  light = vec4(colour,alpha*haze(ray,far));
}
