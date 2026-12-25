layout(location = 0) in vec4 a;
layout(location = 1) in vec4 b;
out vec2 spot;
out float dark;
void main() {
  spot = b.xy;
  dark = a.w;
  gl_Position = lens * vec4(a.xyz - eye.xyz, 1.0);
}
