in vec4 tread;
in vec3 position;
in float dark;
uniform sampler2D clouds;
layout(location = 0) out vec4 out_tint;
layout(location = 1) out vec4 out_face;
// Depth of the blocks and the two lips pushed up along the track.
// The centre and both sides of each pixel share a filter width.
vec2 contact(vec2 at, vec4 filterSpan, float grit) {
  float scale = filterSpan.x, span = filterSpan.y;
  float crosscut = filterSpan.z, lane = filterSpan.w;
  float drag = tread.z;
  vec2 gaps = tread_pattern(at.x,at.y,clamp(0.47*scale,0.018,0.32),
                             clamp(0.5*span,0.012,0.24),crosscut);
  // Integrate the gaps below a pixel. Slip first wipes out the
  // cross cuts, then scours away the longitudinal grooves.
  float bars = mix(0.18,gaps.x,crosscut)*(1.0-drag);
  float slots = mix(0.16,gaps.y,lane)*(1.0-0.84*drag*drag);
  float blockFace = 1.0-max(bars,slots);
  float x = abs(at.x) + 0.092*grit;
  float w = min(0.21,0.48*span);
  float contactBand = 1.0-smoothstep(0.79-w,0.99+w,x);
  float berm = 1.0-smoothstep(0.018,0.155+w,abs(x-0.976));
  berm *= lane*(0.39+0.61*drag);
  float pressed = contactBand*mix(0.19,1.0,blockFace);
  return vec2(pressed, berm);
}

float relief(vec2 at, vec4 span, float grit) {
  return dot(contact(at,span,grit),vec2(-0.0026,0.0040));
}

void main() {
  vec3 dx = dFdx(position), dy = dFdy(position);
  float span = fwidth(tread.x);
  float scale = fwidth(tread.y) + 0.84 * span;
  float crosscut = 1.0-smoothstep(0.18,0.82,scale);
  float lane = 1.0-smoothstep(0.07,0.32,span);
  float water = tread.w;
  vec2 road = position.xz + eye.xz;
  vec2 grit = texture(clouds,road*0.058).rg-0.5;
  vec4 filterSpan = vec4(scale,span,crosscut,lane);
  vec2 mark = contact(tread.xy,filterSpan,grit.y);
  float pressed = mark.x, berm = mark.y;
  float compact = dark / (0.30+0.93*dark);
  float weight = clamp(compact*(1.0+grit.x*0.82),0.0,0.82);
  vec3 clay = mix(vec3(0.097,0.078,0.063),vec3(0.060,0.056,0.053),water);
  vec3 soil = mix(clay,vec3(0.29,0.239,0.18),berm);
  out_tint = vec4(soil,clamp(weight*(pressed+berm*0.57),0.0,0.84));

  // Orient the banks and compacted tread in the actual road plane.
  // The blend retains the underlying stone relief and water wakes.
  vec3 axis = cross(dx,dy);
  vec3 n = axis*sign(axis.y)*inversesqrt(max(1.e-23,dot(axis,axis)));
  vec3 tx = cross(dy,n), ty = cross(n,dx);
  float det = dot(dx,tx);
  // Difference the filtered height explicitly. Derivatives of a
  // width computed with fwidth are undefined on some GPUs.
  vec2 du = dFdx(tread.xy)*0.5, dv = dFdy(tread.xy)*0.5;
  float u = relief(tread.xy+du,filterSpan,grit.y) - relief(tread.xy-du,filterSpan,grit.y);
  float v = relief(tread.xy+dv,filterSpan,grit.y) - relief(tread.xy-dv,filterSpan,grit.y);
  vec3 grad = (u*tx+v*ty)*(1.0 + 0.56*grit.y);
  vec3 slope = n-sign(det)*grad/max(abs(det),1.e-11);
  vec3 normal = dot(slope,slope)>0.1 ? normalize(slope) : vec3(0,1,0);
  float rough = mix(mix(0.41,0.14,water),0.64,berm);
  float shade = min(0.52,weight*0.65+0.12) * (1.0-smoothstep(0.42,0.86,water));
  out_face = vec4(fold(normal),rough,shade*clamp(0.78*pressed+berm,0.0,1.0));
}
