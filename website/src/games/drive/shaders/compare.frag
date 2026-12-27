in vec2 uv;
uniform sampler2D fresh;
uniform vec2 portion;
uniform float opacity;
layout(location = 0) out vec4 light;

void main() {
  // The target holds premultiplied colour. Composite the nearest
  // surface only, even when both doors project onto one pixel.
  vec4 c = texture(fresh,uv*portion);
  light = c*opacity;
}
