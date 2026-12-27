layout(location = 0) in vec4 a;
layout(location = 1) in vec4 b;
out vec4 tread;
out vec3 position;
out float dark;
void main() {
  tread = b;
  dark = a.w;
  position = a.xyz - eye.xyz;
  gl_Position = lens * vec4(position, 1.0);
}
