// Only a crop around the projected car needs a private depth buffer.
layout(location = 0) in vec3 place;
layout(location = 1) in vec4 face;
layout(location = 2) in vec2 spot;
layout(location = 3) in vec4 tint;
layout(location = 4) in uvec4 trait;

uniform mat4x3 pose[9];
uniform int first;
uniform vec4 crop;
out vec3 at;
out vec3 facing;
out vec3 colour;
out vec2 pattern;
flat out uvec2 surface;

void main() {
  mat4x3 model = pose[first + gl_InstanceID];
  at = model * vec4(place,1.0) - eye.xyz;
  facing = mat3(model)*face.xyz;
  colour = tint.rgb;
  pattern = spot;
  surface = trait.zw;
  // Wiper vertices are expressed in the moving linkage frame.
  if (trait.z == 25u) {
    gl_Position = vec4(2.0,2.0,2.0,1.0);
    return;
  }
  gl_Position = lens_still * vec4(at,1.0);
  vec2 pixel = (gl_Position.xy + gl_Position.w) * (0.5*size.xy);
  gl_Position.xy = 2.0*(pixel-crop.xy*gl_Position.w)/crop.zw - gl_Position.w;
}
