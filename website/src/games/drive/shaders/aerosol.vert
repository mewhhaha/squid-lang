// A volume of mist shed by one tread. The ellipsoid moves through
// the world after release. A camera may be inside the volume.
layout(location = 0) in vec4 centre;
layout(location = 1) in vec4 span;
layout(location = 2) in vec4 trail;
uniform sampler2DArrayShadow shadows;
out vec3 to_pixel;
flat out mat3 basis;
flat out vec3 offset;
flat out vec4 medium;
flat out vec3 inscatter;

// A screen coordinate x is inside a projected interval when
// (c.x - x*c.w)^2 <= dot(horizontal-x*depth, horizontal-x*depth).
// Solve the tangent planes, avoiding the huge rectangle obtained
// by projecting every radius at the nearest possible depth.
vec2 interval(vec3 a,vec3 z,float x,float w,float plane,float r2) {
  float v = dot(a,a);
  float q = dot(a,z);
  float det = w*w-r2;
  float b = x*w-q;
  float root = sqrt(max(0.0,b*b-det*(x*x-v)));
  // A tangent exactly parallel to the eye plane has no finite
  // intercept. Fall back to the full interval in that narrow case.
  if (abs(det)<0.00001) return vec2(-1,1);
  vec2 limits = (b+vec2(-root,root))/det;
  if (w-plane>=sqrt(r2)) return limits;
  // Crossing the near plane leaves a cap. A bound can now fall
  // either at the tangent or on that cap. At a tangent the depth
  // is root / distance, where distance has the sign of its ray.
  vec2 distance = vec2(-1,1)*(limits*w-x);
  vec2 edge = vec2(x+(plane-w)*q/r2);
  float extent = sqrt(max(0.0,(v-q*q/r2)*(1.0-(plane-w)*(plane-w)/r2)));
  edge = (edge+vec2(-extent,extent))/plane;
  if (distance.x<=0.0 || root<distance.x*plane) limits.x = edge.x;
  if (distance.y<=0.0 || root<distance.y*plane) limits.y = edge.y;
  return limits;
}

bool outside(vec3 a,vec3 z,float x,float w) {
  return w-x < -length(z-a) || w+x < -length(z+a);
}

void main() {
  vec3 right = vec3(span.y,0,-span.x);
  vec3 up = vec3(0,1,0);
  vec3 along = vec3(span.x,0,span.y);
  vec3 p = centre.xyz-eye.xyz;
  basis = transpose(mat3(right/span.z,up/span.w,along/trail.x));
  offset = basis * (-p);

  vec4 c = lens*vec4(p,1);
  vec3 a = (lens*vec4(right*span.z,0)).xyw;
  vec3 b = (lens*vec4(up*span.w,0)).xyw;
  vec3 d = (lens*vec4(along*trail.x,0)).xyw;
  vec3 depth = vec3(a.z,b.z,d.z);
  vec3 horizontal = vec3(a.x,b.x,d.x);
  vec3 vertical = vec3(a.y,b.y,d.y);
  vec2 corner = vec2(gl_VertexID%2, gl_VertexID/2);
  float plane = 1.0/(unlens[3].w-unlens[2].w);
  if (c.w+length(depth) <= plane ||
      outside(horizontal,depth,c.x,c.w) || outside(vertical,depth,c.y,c.w)) {
    gl_Position = vec4(-2,-2,0,1);
    return;
  }
  float r2 = dot(depth,depth);
  vec2 x = interval(horizontal,depth,c.x,c.w,plane,r2);
  vec2 y = interval(vertical,depth,c.y,c.w,plane,r2);
  // Allow for rounding at a distant tangent.
  vec2 extent = mix(vec2(x.x,y.x),vec2(x.y,y.y),corner);
  vec2 ndc = clamp(extent+(2.0*corner-1.0)*size.zw,-1.0,1.0);
  gl_Position = vec4(ndc,0,1);
  to_pixel = (unlens*vec4(ndc,-1,1)).xyz*plane;
  float distance_to_eye = length(p);
  vec3 dir = p/max(distance_to_eye,0.001);
  float exposed = sunlight(shadows,p,distance_to_eye);
  float forward = pow(max(dot(dir,sun.xyz),0.0),5.0);
  vec3 sky = from_above(up);
  vec3 light = spray_light(shadows,centre.xyz);
  vec3 tint = mix(vec3(0.87,0.90,0.91),vec3(0.40,0.29,0.20),trail.z);
  inscatter = tint * (0.43*sky + SUN*exposed*(0.077+0.38*forward) + 0.82*light);
  medium = vec4(centre.w,trail.y,trail.w,haze(dir,distance_to_eye));
}
