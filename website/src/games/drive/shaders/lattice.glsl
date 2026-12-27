// Light seen through the glazing. Both inside and outside views
// query the same field in chassis space. Three layers hold the
// affine coefficients of red, green and blue respectively.
uniform highp sampler2DArray incident;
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

vec3 admitted(vec3 p,vec3 n) {
  // A pair of bilinear taps per colour, one per depth slice.
  vec3 coord = clamp((p-floor_corner)/(roof_corner-floor_corner),0.0,1.0)*vec3(lattice-1);
  float lower = min(floor(coord.z),float(lattice.z-2));
  vec2 step_z = vec2(1.0/float(lattice.z),0.0);
  vec2 a = (coord.xy+0.5)/vec2(lattice.xy);
  a.x = (a.x+lower)*step_z.x;
  vec2 b = a + step_z;
  float t = coord.z-lower;
  vec4 r = mix(textureLod(incident,vec3(a,0),0.0),textureLod(incident,vec3(b,0),0.0),t);
  vec4 g = mix(textureLod(incident,vec3(a,1),0.0),textureLod(incident,vec3(b,1),0.0),t);
  vec4 bl = mix(textureLod(incident,vec3(a,2),0.0),textureLod(incident,vec3(b,2),0.0),t);
  // Cosine convolution, with a little diffuse light returned by
  // nearby trim. Restrict negative lobes on the unlit side.
  vec4 direction = vec4(0.25,0.5*n);
  return max(vec3(0),vec3(dot(r,direction),dot(g,direction),dot(bl,direction))) + 0.086*vec3(r.x,g.x,bl.x);
}

vec3 cabin_light(vec3 normal,vec3 arriving) {
  return 0.48*from_above(normal) + 2.12*arriving;
}
