in vec3 to_pixel;
flat in mat3 basis;
flat in vec3 offset;
flat in vec4 medium;
flat in vec3 inscatter;
uniform sampler2D clouds;
uniform highp sampler2D depths;
layout(location = 0) out vec4 light;

// Integrate (1-r²)² exactly along a chord clipped by the opaque
// surface and the eye. The ray is in metres, q in ellipsoid radii.
float integral(float t,float b) {
  float s = t*t;
  return t*(b*b+s*(s*0.2-b*(2.0/3.0)));
}

void main() {
  float start = length(to_pixel);
  vec3 dir = to_pixel/start;
  vec3 axis = basis * dir;
  float scale = length(axis);
  vec3 tangent = axis/scale;
  float mid = -dot(offset,tangent);
  vec3 q = offset + mid*tangent;
  float b = 1.0-dot(q,q);
  if (b<=0.0) discard;
  float h = sqrt(b);
  vec2 uv = gl_FragCoord.xy*size.zw;
  vec4 end = unlens*vec4(uv*2.0-1.0,textureLod(depths,uv,0.0).r*2.0-1.0,1.0);
  float first = max(-h,start*scale-mid);
  float last = min(h,scale*length(end.xyz/end.w)-mid);
  if (first>=last) discard;
  float column = (integral(last,b)-integral(first,b))/scale;
  float t = (mid+0.5*(last+first))/scale;
  vec3 at = eye.xyz+dir*t-vec3(0.31,0.09,0.12)*eye.w;
  // Advect one continuous field across overlapping volumes, with
  // finer curls close to the road as the aerosol leaves the tread.
  vec2 coord = vec2(at.x-0.64*at.z,at.y+0.41*at.z);
  vec2 body = textureLod(clouds,coord*0.31,1.5).rg-0.5;
#ifdef LOW_COST
  float noise = clamp(1.0+2.6*body.x,0.15,1.85);
#else
  float curl = textureLod(clouds,coord*1.57+0.48*body+0.09*medium.y,1.3).b;
  float noise = clamp(1.0+2.49*body.x+2.22*(curl-0.5),0.08,1.95);
#endif
  float tau = medium.x*column*noise*(0.92+0.16*medium.z);
  light = vec4(inscatter,medium.w*(1.0-exp(-tau)));
}
