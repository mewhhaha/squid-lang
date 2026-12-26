// A 32 m patch anchored to whole cells in the world. The previous
// solution shifts by an integer amount as the eye moves, so an old
// wave neither follows the camera nor blurs through resampling.
uniform sampler2D ripples;
uniform sampler2D pressure;
uniform ivec2 offset;
uniform float dt;
out vec4 field;

float depth_change(ivec2 cell) {
  vec2 amount = texelFetch(pressure, cell, 0).rg;
  return 0.016 * (amount.x - amount.y);
}

void main() {
  ivec2 extent = textureSize(ripples, 0);
  ivec2 here = ivec2(gl_FragCoord.xy);
  ivec2 last = here + offset;
  ivec2 border = min(here, extent-1-here);
  if (min(border.x,border.y) < 1) {
    field=vec4(0);
    return;
  }
  float m = float(extent.x) / 32.0;
  ivec2 dx = ivec2(1,0), dz = ivec2(0,1);
  vec2 state = vec2(0);
  vec4 around = vec4(0);
  if (all(greaterThan(last,ivec2(0))) && all(lessThan(last,extent-1))) {
    state = texelFetch(ripples,last,0).rg;
    around = vec4(texelFetch(ripples,last-dx,0).r,texelFetch(ripples,last+dx,0).r,
                  texelFetch(ripples,last-dz,0).r,texelFetch(ripples,last+dz,0).r);
  }
  // Linear shallow-water waves on a representative 29 mm flooded rut.
  // c² = g h. A five-point Laplacian and semi-implicit Euler are stable
  // up to c dt / dx = 1/sqrt(2). The finest grid reaches 0.43.
  float laplace = (dot(around,vec4(1))-4.0*state.r) * m*m;
  float v = (state.g + dt * 9.81 * 0.029 * laplace) * exp(-dt*3.1);
  float h = (state.r + dt*v) * exp(-dt*0.92) + depth_change(here);
  // Keep the new displacement visible on the first frame of contact.
  around += vec4(depth_change(here-dx),depth_change(here+dx),
                 depth_change(here-dz),depth_change(here+dz));
  vec2 slope = 0.5 * m * (around.yw-around.xz);
  // An absorbing margin prevents waves reflecting from the moving edge.
  float keep = smoothstep(0.0,1.30,float(min(border.x,border.y))/m);
  field = vec4(clamp(h,-0.032,0.032),clamp(v,-0.5,0.5),slope) * keep;
}
