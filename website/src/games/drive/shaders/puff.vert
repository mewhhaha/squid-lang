// Smoke, spray and dust. Eight numbers each: place, size, kind, strength, turn, age.
layout(location = 0) in vec4 a;
layout(location = 1) in vec4 b;
uniform vec3 right;
uniform vec3 up;
out vec2 spot;
out vec4 puff;
out vec3 at;
void main() {
  vec2 c = vec2(gl_VertexID % 2, gl_VertexID / 2) * 2.0 - 1.0;
  spot = c;
  puff = b;
  float s = sin(b.z), k = cos(b.z);
  vec2 q = mat2(k, s, -s, k) * c * a.w;
  at = a.xyz - eye.xyz + right * q.x + up * q.y;
  gl_Position = lens * vec4(at, 1.0);
}
