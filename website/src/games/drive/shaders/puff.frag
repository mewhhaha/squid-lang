in vec2 spot;
in vec4 puff;
in vec3 at;
flat in vec3 shape;
flat in vec3 lighting;
in vec2 bead;
flat in float exposed_to_sun;
uniform vec3 right;
uniform vec3 up;
uniform samplerCube mirror;
uniform sampler2D clouds;
uniform sampler2DArray materials;
uniform highp sampler2D depths;
layout(location = 0) out vec4 light;
void main() {
  float r = length(spot);
  if (r > 1.0 && (puff.x < 7.5 || puff.x > 9.5)) discard;
  vec2 uv = gl_FragCoord.xy * size.zw;
  vec4 q = unlens * vec4(uv * 2.0 - 1.0, textureLod(depths,uv,0.0).r * 2.0 - 1.0,1.0);
  float separation = length(q.xyz/q.w)-length(at);
  if(separation<=0.0) discard;
  vec3 sky = from_above(vec3(0.0,1.0,0.0));
  float mu = dot(normalize(at),sun.xyz);
  float visible = smoothstep(0.38,1.38,length(at));
  if (puff.x > 8.5 && puff.x < 9.5) {
    // At first the core glows yellow. Cool through red over the
    // short flight. A longer exposure spreads the same light out.
    float heat = 1.0-puff.w;
    float core = 1.0-smoothstep(0.0,0.78,abs(spot.y));
    float tail = (1.0-smoothstep(0.60,1.0,abs(spot.x)))*(0.71+0.29*spot.x);
    float alpha = puff.y * visible * core * tail * shape.y / sqrt(shape.x);
    vec3 glow = vec3(1.0,0.065+0.51*heat*heat,0.071*heat*heat);
    light = vec4(glow*(3.6+shape.z*3.1)*heat*heat,alpha);
    return;
  }
  if (puff.x > 7.5 && puff.x < 8.5) {
    // Same leaf atlas as the litter. Cover sub-pixel silhouettes
    // smoothly when the leaf turns over or sails into the distance.
    vec2 st = mix(vec2(0.703,0.774),vec2(0.938,0.390),spot*0.5+0.5);
    vec4 leaf = texture(materials,vec3(st,12.0));
    vec3 tint = mix(vec3(0.88,0.18,0.052),vec3(2.35,0.91,0.22),shape.z);
    vec3 albedo = leaf.rgb * leaf.rgb * tint;
    float edge = smoothstep(0.065,0.72,leaf.a);
    vec3 radiance = sky * (0.50+0.39*shape.x) + SUN * shape.y * (0.26+0.57*max(0.0,mu));
    light = vec4(albedo*(radiance+lighting*1.35),edge*puff.y*visible);
    return;
  }
  if (puff.x > 2.5 && puff.x < 5.5) {
    // Individual facets are subpixel here. Integrate their area instead.
    float broken = 0.13*(shape.z-0.5);
    bool drop = abs(puff.x-4.0)<0.5;
    float edge = drop ? 0.9 : 0.76+broken;
    float alpha = (1.0-smoothstep(edge-0.21,edge+0.095,r))*puff.y;
    alpha *= visible*shape.y/sqrt(shape.x);
    vec3 c;
    if(drop) {
      // Bend the view through both surfaces of the drop. Taking
      // the second normal at the end of the chord turns the reflected
      // canopy upright on the rim and upside down in the centre.
      vec3 ray = normalize(at);
      vec3 radial = right*bead.x + up*bead.y;
      radial -= ray * dot(ray,radial);
      float side = min(0.998,r/edge);
      float facing = sqrt(1.0-side*side);
      vec3 normal = radial*(side/max(length(radial),0.0001))-ray*facing;
      vec3 inside = refract(ray,normal,0.7502);
      vec3 exit_normal = normal-2.0*dot(normal,inside)*inside;
      vec3 through = refract(inside,-exit_normal,1.333);
      vec3 reflected = reflect(ray,normal);
      float fresnel = 0.0204 + 0.9796*pow(1.0-facing,5.0);
      float mip = 2.4 + (1.0-shape.y)*2.1;
      vec3 wet = textureLod(mirror,through,mip).rgb;
      vec3 shine = textureLod(mirror,reflected,mip).rgb;
      float sunspot = pow(max(0.0,dot(reflected,sun.xyz)),64.0) * exposed_to_sun;
      c = mix(wet,shine,fresnel) + lighting*(0.29+1.24*fresnel);
      c += SUN * sunspot * (0.27+2.55*fresnel);
      alpha *= 0.54 + 0.36*fresnel;
    } else {
      vec3 albedo = puff.x < 3.5 ? vec3(0.084,0.048,0.025) : vec3(0.19,0.17,0.15);
      float facet = 0.46+0.24*sin(puff.z+shape.z*19.0);
      c = albedo*(0.31+shape.z)*(sky*0.52+SUN*facet*0.34+lighting*2.7);
    }
    light = vec4(c,alpha);
    return;
  }
  if (puff.x > 5.5) {
    // Sample a drifting field in world space so the fine eddies
    // connect across successive pulses instead of rotating with them.
    vec3 pos = eye.xyz + at - vec3(0.31,0.42,0.0)*eye.w;
    vec2 flow = vec2(pos.x - pos.z*0.65, pos.y + pos.z*0.34);
    vec2 eddy = texture(clouds,flow*0.63).rg - 0.5;
    float curl = texture(clouds,flow * 1.53 + eddy * 0.31 + puff.w*0.09).b;
    float edge = r + eddy.x * 0.56 + (curl - 0.5) * 0.55;
    float alpha = (1.0 - smoothstep(0.04,1.0,edge)) * puff.y;
    alpha *= 0.38 + 1.1 * smoothstep(0.15,0.82,curl);
    alpha *= visible * smoothstep(0.0,0.07 + 0.35*puff.w,separation);
    vec3 tint = puff.x > 6.5 && puff.x < 7.5 ? vec3(0.50,0.67,0.87) : vec3(0.87,0.89,0.91);
    light = vec4(tint*(sky*0.68 + SUN*(0.075+0.18*max(mu,0.0)) + lighting),alpha);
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
