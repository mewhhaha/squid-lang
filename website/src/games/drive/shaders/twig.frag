in vec2 st;
in vec3 colour;
flat in uint kind;
uniform sampler2DArray materials;

layout(location = 0) out vec4 cluster;
void main() {
  if (kind == 0u) {
    cluster = vec4(colour,1.0);
    return;
  }
  if (kind == 2u) {
    // At the size of one spray, the finest needles are subpixel.
    vec4 tip = texture(materials,vec3(st,8.0));
    cluster = vec4(tip.rgb * colour * 1.26, smoothstep(0.065,0.71,tip.a));
    return;
  }
  vec4 leaf = texture(materials,vec3(st,12.0));
  cluster = vec4(leaf.rgb * colour, leaf.a);
}
