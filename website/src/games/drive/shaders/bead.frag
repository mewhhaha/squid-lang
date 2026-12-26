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
  float reach = r * width + 0.28;
  float film = sqrt(max(0.0,1.0-dot(v,v)/(reach*reach))) * wet * min(0.56,0.27*reach);

  // The same cap as rain.volume in mm. Its sphere has its centre
  // (R-h) behind the pane. Wobble while a fresh drop settles.
  float h = min(1.9,0.56*r);
  float inset = (r*r - h*h)/(2.0*h);
  float wobble = 0.12 * exp(-variation.y*13.0) * sin(variation.y*85.0);
  vec2 q = offset / r;
  q.x *= 1.04 + 0.069*sin(wave + q.y * 3.2);
  q.y *= 0.96 + 0.08*cos(wave + q.x * 2.0);
  float d2 = r*r * dot(q,q);
  float cap = sqrt(max(inset*inset,(inset+h)*(inset+h)-d2)) - inset;
  // 2.4 mm of headroom includes thin overlapping films.
  float height = max(film,cap*(1.0+wobble)) * shape.w / 2.4;
  layer = vec2(height, height * max(0.0,-variation.x));
}
