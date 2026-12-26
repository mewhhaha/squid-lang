// Bake the hundreds of individual leaves once into the canopy texture.
layout(location = 0) in vec3 place;
layout(location = 2) in vec2 spot;
layout(location = 3) in vec4 tint;
layout(location = 4) in uvec4 trait;

out vec2 st;
out vec3 colour;
flat out uint kind;

void main() {
  gl_Position = vec4((place.xy-0.5)*vec2(1.70,1.88)-vec2(0.055,0.015),0.0,1.0);
  st = spot;
  colour = tint.rgb;
  kind = trait.z;
}
