// The glass is a plane through the base of the windscreen. Reflect
// each point of the actual dashboard in it, leaving the light and
// the surface normal on the inside of the car.
layout(location = 0) in vec3 place;
layout(location = 1) in vec4 face;
layout(location = 3) in vec4 tint;
layout(location = 4) in uvec4 trait;

uniform mat4 model;
uniform vec4 glass_plane;

out vec3 at;
out vec3 normal;
out vec3 albedo;
out vec2 finish;

void main() {
  at = (model * vec4(place,1.0)).xyz - eye.xyz;
  normal = mat3(model) * face.xyz;
  albedo = tint.rgb * tint.rgb;
  finish = vec2(trait.x,trait.w) / 255.0;
  float depth = glass_plane.w - dot(glass_plane.xyz,at);
  vec3 virtual_at = at + 2.0 * depth * glass_plane.xyz;
  gl_Position = lens_still * vec4(virtual_at,1.0);
}
