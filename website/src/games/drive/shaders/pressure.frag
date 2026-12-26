in vec2 across;
flat in float span;
flat in float weight;
out vec2 displaced;
void main() {
  // Overlaps of consecutive sweeps add to one. The two raised ridges
  // displace as much water as the tread removes from the middle.
  float fade = smoothstep(-1.0,1.0,across.x) - smoothstep(-1.0,1.0,across.x-span);
  float r2 = across.y*across.y;
  float volume = (2.0*r2-1.0)*exp(-r2)*weight*fade;
  // Separate positive and negative contributions for additive RG8.
  displaced=max(vec2(volume,-volume),0.0);
}
