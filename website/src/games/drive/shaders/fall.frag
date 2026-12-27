uniform highp sampler2D depths;
in vec2 across;
flat in vec2 shift;
flat in vec4 glow_of_drop;
layout(location = 0) out vec4 light;

#ifdef REBOUND
uniform sampler2D sharp;
uniform samplerCube mirror;
flat in vec3 direct;   // after testing the terrain and tree shadows
flat in vec3 centre;   // relative to the eye at the end of the exposure
flat in vec4 contact;  // plane normal and height of the sphere above it
flat in vec4 shape;    // motion in screen space, half streak, radius in pixels

vec3 behind(vec3 ray) {
  vec3 woods = textureLod(mirror,ray,2.1).rgb;
  float down = -dot(ray,contact.xyz);
  if (down<0.036) return woods;
  // Meet the tangent plane of the panel, then use the resolved colour
  // of the actual bodywork. Reject foreground objects and screen edges.
  float distance_to_paint = contact.w/down;
  vec4 hit = lens_still*vec4(centre+ray*distance_to_paint,1.0);
  if (hit.w<=0.06) return woods;
  vec2 uv = hit.xy/hit.w*0.5+0.5;
  float border = max(abs(uv.x-0.5),abs(uv.y-0.5));
  if (border>=0.5 || textureLod(depths,uv+shift,0.0).r<gl_FragCoord.z) return woods;
  float fade = (1.0-smoothstep(0.43,0.50,border))*(1.0-smoothstep(0.33,0.61,distance_to_paint));
  return mix(woods,textureLod(sharp,uv,0.0).rgb,fade);
}

vec4 airborne() {
  vec2 dir = shape.xy;
  float width = shape.w;
  float spread = 0.80+0.88*width;
  vec2 delta = across*vec2(spread,spread+shape.z);
  delta.y -= clamp(delta.y,-shape.z,shape.z);
  float r = length(delta);
  float coverage = 1.0-smoothstep(width-0.58,width+0.58,r);
  if (coverage<=0.0) return vec4(0.0);

  // Project the cap in a basis perpendicular to the actual viewing ray.
  vec3 d = normalize(centre);
  vec3 up = vec3(lens_still[0].y,lens_still[1].y,lens_still[2].y);
  vec3 right = normalize(cross(d,up));
  up = cross(right,d);
  vec2 xy = (dir*delta.y + vec2(dir.y,-dir.x)*delta.x)/max(max(0.68,width),1.01*r);
  float cosine = sqrt(max(0.0,1.0-dot(xy,xy)));
  vec3 n = xy.x*right+xy.y*up-d*cosine;
  // Entry, chord and exit of a spherical water drop. The sky is
  // inverted in the transmitted image and upright in the reflection.
  vec3 internal = refract(d,n,1.0/1.333);
  vec3 other = n - 2.0*dot(n,internal)*internal;
  vec3 through = refract(internal,-other,1.333);
  vec3 bounce = reflect(d,n);
  float f = 0.0204 + 0.9796*pow(1.0-cosine,5.0);
  vec3 sky = textureLod(mirror,bounce,1.6).rgb;
  float glint = smoothstep(0.976,1.0,dot(sun.xyz,bounce));
  vec3 optical = mix(sky,behind(through),(1.0-f)*(1.0-f));
  vec3 colour = optical + direct*glint*1.76 + glow_of_drop.rgb*(0.087+0.21*(1.0-cosine));
  return vec4(colour,coverage*glow_of_drop.a);
}
#endif

void main() {
  vec2 uv = gl_FragCoord.xy * size.zw + shift;
  if (textureLod(depths,uv,0.0).r < gl_FragCoord.z) discard;
  float axis = 1.0 - smoothstep(0.67,1.0,abs(across.y));
  float core = 1.0 - smoothstep(0.0,1.0,abs(across.x));
  light = vec4(glow_of_drop.rgb,core*axis*glow_of_drop.a*(0.91+0.09*across.y));
#ifdef REBOUND
  if (shape.w>0.31) light = mix(light,airborne(),smoothstep(0.31,0.86,shape.w));
#endif
}
