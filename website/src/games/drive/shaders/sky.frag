// The same sky lights the road, mirrors, paint and wet glass.
// A 2:1 full panorama is cropped to its upper hemisphere in the file.
in vec2 uv;
uniform mat3 face_turn;
uniform sampler2D panorama;
layout(location = 0) out vec4 light;

void main() {
  vec3 d = normalize(face_turn * vec3(uv * 2.0 - 1.0, 1.0));
  // Place the break in the overcast over the pass. Adjust elevation
  // about the horizon so that the sun aligns with the shadow maps.
  vec2 look = vec2(dot(d.xz,sun.xz), dot(d.xz,vec2(sun.z,-sun.x)));
  float theta = atan(look.y,look.x);
  float h = atan(max(d.y,0.0)*3.073,max(0.00001,length(d.xz)));
  vec2 st = vec2(0.5 + theta / (2.0*PI),1.0 - h * (2.0/PI));
  vec3 cloud = exp2(4.0 * textureLod(panorama, st,0.0).rgb) - 1.0;
  float mu = max(0.0, dot(d,sun.xyz));
  vec3 c = pow(max(cloud,0.0),vec3(1.33)) * vec3(0.35,0.41,0.485);
  c = mix(c,vec3(1.08,1.23,1.39),0.69 * (1.0-smoothstep(0.0,0.22,d.y)));
  c += vec3(1.0,0.63,0.32) * (pow(mu,8.0)*0.43 + pow(mu,115.0)*1.68);
  light = vec4(mix(vec3(0.024,0.031,0.029), c, smoothstep(-0.15,0.003,d.y)),1.0);
}
