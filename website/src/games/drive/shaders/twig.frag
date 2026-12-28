in vec2 st;
in vec3 colour;
flat in uint kind;
uniform sampler2DArray materials;

layout(location = 0) out vec4 cluster;
layout(location = 1) out vec4 relief;

void main() {
  if (kind == 0u) {
    cluster = vec4(colour,1.0);
    relief = vec4(0.5,0.5,0.0,1.0);
    return;
  }
  // Directions across and along this individual blade on the branch
  // sheet. The leaf atlas has the tips at the top (decreasing t).
  vec2 dx = dFdx(st), dy = dFdy(st);
  vec2 across = normalize(vec2(dx.x,dy.x));
  vec2 along = normalize(-vec2(dx.y,dy.y));
  // Neighbouring leaves have different pitch and roll, but keep the
  // same fold either side of the midrib. Derive a stable seed from the
  // two independent tints assigned when the twig was grown.
  vec2 turn = fract(colour.rb * vec2(17.37,21.13) + colour.gg * vec2(9.8,31.5)) - 0.5;
  float roll, pitch, through;
  if (kind == 2u) {
    vec4 tip = texture(materials,vec3(st,8.0));
    cluster = vec4(tip.rgb * colour * 1.26, smoothstep(0.065,0.71,tip.a));
    float stem = st.y > 0.39 ? 0.479 : (st.x < 0.52 ? 0.302 : 0.791);
    roll = 0.75 * turn.x + 0.31 * clamp((st.x-stem)*8.0,-1.0,1.0);
    pitch = 0.73 * turn.y - 0.18;
    through = 0.31 + 0.41 * tip.g;
  } else {
    vec4 leaf = texture(materials,vec3(st,12.0));
    cluster = vec4(leaf.rgb * colour, leaf.a);
    bool top = st.y < 0.402;
    vec2 local = (st - (top ? vec2(0.563,0.399) : vec2(0.3385,0.806)))
               / (top ? vec2(0.125,0.380) : vec2(0.1345,0.401));
    float rib = smoothstep(0.01,0.12,abs(local.x));
    roll = 1.01 * turn.x + 0.29 * rib * sign(local.x) + 0.13 * local.x;
    pitch = 0.96 * turn.y + 0.55 * (local.y + 0.52);
    through = (0.46 + 0.49 * leaf.g) * (0.83 + 0.17 * rib);
  }
  vec2 slope = roll * across + pitch * along;
  relief = vec4(0.5 + 0.44 * slope, through, cluster.a);
}
