uniform sampler2D droplets;

// The central difference of the summed water heights gives one smooth
// optical surface. The trail is much shallower than the bead pulling it.
vec4 surface_at(sampler2D heights, vec2 st) {
  vec2 layer = textureLod(heights,st,0.0).rg;
  if (layer.x<0.004) return vec4(0);
  vec2 a = vec2(textureLodOffset(heights,st,0.0,ivec2(-1,0)).r,
                textureLodOffset(heights,st,0.0,ivec2(0,-1)).r);
  vec2 b = vec2(textureLodOffset(heights,st,0.0,ivec2(1,0)).r,
                textureLodOffset(heights,st,0.0,ivec2(0,1)).r);
  // Close to the perimeter the outer sample can miss the whole
  // cap. Lean towards the one-sided derivative on the wet side.
  vec2 outer = smoothstep(vec2(0.0),vec2(0.065),a+b-2.0*layer.x);
  vec2 slope = (a-b)*(1.0+0.69*outer);
  // Heights are encoded in units of 2.4 mm. The stencil spans 2 mm.
  // Preserve the integrated depth of suspended soil in mm. A thin
  // stain can tint the view even where the glass is nearly flat.
  return vec4(slope*1.2,smoothstep(0.004,0.096,layer.x),layer.y*2.4);
}

vec4 film_sample(vec2 st) { return surface_at(droplets,st); }
