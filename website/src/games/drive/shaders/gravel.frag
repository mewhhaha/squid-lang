// In the material pass, a wet chip sees all the same light, depth,
// shadows and shutter motion as the tread it just left.
in vec3 local;
in vec3 at;
in vec3 radial;
flat in vec2 mineral;
in vec4 now;
in vec4 before;
uniform sampler2DArray materials;
layout(location = 0) out vec4 out_tint;
layout(location = 1) out vec4 out_face;
layout(location = 2) out vec2 out_drift;

void main() {
  float stone = mineral.x;
  float seed = mineral.y;
  vec3 normal = normalize(cross(dFdx(at),dFdy(at)));
  if (dot(normal,at)>0.0) normal = -normal;
  // Damp soil holds rounded lumps. Split stone has sharper faces.
  normal = normalize(mix(normal,normalize(radial),0.58-0.41*stone));
  vec3 p = local*0.058 + seed*vec3(39.1,82.7,51.4);
  vec3 w = normalize(local);
  w *= w;
  float layer = 2.0-2.0*stone;
  vec3 soil = texture(materials,vec3(p.yz,layer)).rgb*w.x
            + texture(materials,vec3(p.zx,layer)).rgb*w.y
            + texture(materials,vec3(p.xy,layer)).rgb*w.z;
  float shade = fract(seed*13.02);
  vec3 tint = mix(vec3(0.112,0.057,0.024),vec3(0.205,0.174,0.145),stone);
  tint *= (0.65+0.61*shade)*(0.57+3.1*soil*soil);
  float rough = 0.71 - 0.32*mood.x + 0.12*shade;
  out_tint = vec4(sqrt(clamp(tint,0.0,1.0)),0.96);
  out_face = vec4(fold(normal),rough,0.0);
  out_drift = before.w>0.01 ? (now.xy/now.w-before.xy/before.w)*0.5 : vec2(0);
}
