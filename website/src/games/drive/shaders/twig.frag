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
  vec4 leaf = texture(materials,vec3(st,12.0));
  cluster = vec4(leaf.rgb * colour, leaf.a);
}
