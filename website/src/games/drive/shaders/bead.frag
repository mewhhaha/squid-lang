in vec2 offset;
flat in vec4 shape;
flat in vec2 variation;
layout(location = 0) out vec2 layer;

void main() {
  vec2 trail = shape.xy;
  float r = shape.z;
  float t = clamp(dot(offset,trail) / max(0.001,dot(trail,trail)),0.0,1.0);
  vec2 v = offset - trail * t;
  // A thread of water behind a heavier head, with a ragged meniscus.
  float wet = 1.0 - t;
  float wave = variation.x * 23.0;
  // A rivulet bends around pinned spots. Keep both ends attached
  // when drops merge, and taper the bend to zero on short trails.
  float span = length(trail);
  vec2 normal = vec2(-trail.y, trail.x) / max(0.001, span);
  v -= normal * min(0.42*r, 0.079*span) * sin(wave + 2.2*t) * 4.0*t*wet;
  float width = mix(0.08,0.37,wet) * (1.0+0.12*sin(40.0*t+wave));
  float film = clamp(1.0 - length(v) / (r * width + 0.28),0.0,1.0) * wet;
  vec2 q = offset / r;
  q.x *= 1.04 + 0.069*sin(wave + q.y * 3.2);
  q.y *= 0.96 + 0.08*cos(wave + q.x*2.0);
  float bead = sqrt(max(0.0, 1.0-dot(q,q)));
  float settling = 1.0 + 0.12 * exp(-variation.y*13.0) * sin(variation.y*85.0);
  float height = max(0.43*film,bead*settling) * min(0.82,r*0.154) * shape.w;
  layer = vec2(height, height * max(0.0, -variation.x));
}
