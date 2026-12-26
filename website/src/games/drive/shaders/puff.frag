in vec2 spot;
in vec4 puff;
in vec3 at;
flat in vec3 shape;
flat in vec3 lighting;
uniform sampler2D clouds;
uniform highp sampler2D depths;
layout(location = 0) out vec4 light;
void main() {
  float r = length(spot);
  if (r > 1.0) discard;
  vec2 uv = gl_FragCoord.xy * size.zw;
  vec4 q = unlens * vec4(uv * 2.0 - 1.0, textureLod(depths,uv,0.0).r * 2.0 - 1.0,1.0);
  float separation = length(q.xyz/q.w)-length(at);
  if(separation<=0.0) discard;
  vec3 sky = from_above(vec3(0.0,1.0,0.0));
  float mu = dot(normalize(at),sun.xyz);
  float visible = smoothstep(0.38,1.38,length(at));
  if (puff.x > 2.5) {
    float angle = atan(spot.y,spot.x)+puff.z;
    float broken = sin(angle*5.0)*0.084+cos(angle*3.0)*0.09;
    bool drop = abs(puff.x-4.0)<0.5;
    float edge = drop ? 0.9 : 0.76+broken;
    float alpha = (1.0-smoothstep(edge-0.21,edge+0.095,r))*puff.y;
    alpha *= visible*shape.y/sqrt(shape.x);
    vec3 c;
    if(drop) {
      float glint = pow(max(0.0,1.0-length(spot-vec2(-0.2,0.24))),4.0);
      c = sky*(0.30+glint*3.4) + lighting*(0.9+glint*5.0) + SUN*glint*0.42;
      alpha *= 0.41+0.51*glint;
    } else {
      vec3 albedo = puff.x < 3.5 ? vec3(0.084,0.048,0.025) : vec3(0.19,0.17,0.15);
      float facet = 0.44+0.42*sin(floor(angle*1.6)*2.1+puff.z);
      c = albedo*(0.31+shape.z)*(sky*0.52+SUN*facet*0.34+lighting*2.7);
    }
    light = vec4(c,alpha);
    return;
  }
  float body = texture(clouds,spot * 0.21 + shape.z*0.37).r * 0.7 + texture(clouds,spot*0.55+shape.z).g * 0.5;
  float a = (1.0-smoothstep(0.11,1.0,r+(0.62-body)*0.89)) * puff.y;
  a *= clamp(separation*2.1,0.0,1.0) * visible;
  vec3 tint = puff.x < 0.5 ? vec3(0.47,0.41,0.33) : puff.x < 1.5 ? vec3(0.79,0.86,0.91) : vec3(0.21,0.13,0.067);
  float rim_light = 0.063+0.37*pow(max(mu,0.0),6.0);
  vec3 c = tint * (sky*0.46 + SUN*rim_light*0.51 + lighting);
  light = vec4(c, a);
}
