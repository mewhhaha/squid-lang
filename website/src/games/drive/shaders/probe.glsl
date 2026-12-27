// The faces turn over on different frames. A stationary surface
// belongs to the centre from which its particular face was captured.
int cube_side(vec3 d) {
  vec3 a = abs(d);
  if (a.x >= max(a.y,a.z)) return d.x>0.0 ? 0 : 1;
  if (a.y >= a.z) return d.y>0.0 ? 2 : 3;
  return d.z>0.0 ? 4 : 5;
}

vec3 relative_to_face(vec3 p, vec3 ray) {
  return p + (probe_at - captured[cube_side(ray)].xyz);
}

// Ray entry in a car-sized box, in metres. Only used to aim
// the first lookup. The colour comes from the actual bodywork.
float box_entry(vec3 p, vec3 inverse, vec3 half_size) {
  vec3 mid = -p * inverse;
  vec3 radius = half_size * abs(inverse);
  vec3 a = mid-radius;
  vec3 b = mid+radius;
  float t = max(a.x,max(a.y,a.z));
  return t>0.0 && t<min(b.x,min(b.y,b.z)) ? t : 1000.0;
}

float passing_car(vec3 p, vec3 ray, out int index) {
  index = 1;
  float first = 1000.0;
  for (int i=1; i<6; i++) {
    vec3 local = p+(probe_at-cars[i].xyz);
    float along = dot(-local,ray);
    if (along <= 0.0 || along>18.0 || dot(local,local)-along*along>6.25) continue;
    vec3 up = upright[i].xyz;
    vec3 axis = heading[i].xyz;
    mat3 body = mat3(cross(up,axis),up,axis);
    vec3 origin = local*body;
    vec3 d = ray*body;
    vec3 inv = mix(vec3(-1),vec3(1),greaterThanEqual(d,vec3(0)))/max(abs(d),vec3(0.00001));
    float l = heading[i].w;
    float w = upright[i].w;
    float lower = box_entry(origin-vec3(0,0.54,0),inv,vec3(w,0.4,l));
    float upper = box_entry(origin-vec3(0,1.10,-0.16*l),inv,vec3(0.85*w,0.225,0.57*l));
    float hit = min(lower,upper);
    if (hit<first) {
      first = hit;
      index = i;
    }
  }
  return first;
}

// Reconstruct that point in the pose on the face where its
// image was captured. A fast overtake can move it by a car width.
mat3 old_frame(int index, int face, out vec3 translation) {
  int k = face*15 + index-1;
  vec3 axis = capture_cars[k+5].xyz;
  vec3 up = capture_cars[k+10].xyz;
  translation = capture_cars[k].xyz - captured[face].xyz;
  return mat3(cross(up,axis),up,axis);
}

vec3 converge(samplerCube atlas, vec3 p, vec3 ray, float level) {
  float slope = dot(probe_plane.xyz,ray);
  float height = max(0.01,dot(probe_plane.xyz,p)+probe_plane.w);
  float ground = slope < -0.01 ? height / -slope : 1000.0;
  int index;
  float vehicle = passing_car(p,ray,index);
  if (vehicle<ground) {
    vec3 up = upright[index].xyz;
    vec3 axis = heading[index].xyz;
    mat3 body = mat3(cross(up,axis),up,axis);
    vec3 point = p+ray*vehicle;
    vec3 local = (point+(probe_at-cars[index].xyz))*body;
    int side = cube_side(point);
    vec3 translation;
    mat3 pose = old_frame(index,side,translation);
    vec3 seek = translation + pose*local;
    int moved = cube_side(seek);
    if (moved!=side) {
      pose = old_frame(index,moved,translation);
      seek = translation + pose*local;
    }
    float inv = textureLod(atlas,seek,min(0.8,level)).a;
    if (inv<0.0) {
      // Correct the box estimate with the sampled surface of
      // the door or wing. Treat a miss as a view of the road.
      float delta = clamp(-1.0/inv-length(seek),-0.15,0.15);
      return normalize(seek+pose*(ray*body)*delta);
    }
  }

  float reach = min(9.0,ground);
  vec3 u = normalize(relative_to_face(p,ray)+ray*reach);
  u = normalize(relative_to_face(p,u)+ray*reach);
  if (ground<3.6) return u;

  // If a reflected surface is D metres from the probe, its
  // direction's component perpendicular to the ray is offset/D.
  // Alpha holds 1/D. A negative value belongs to another moving
  // car, so keep its position relative to the player. The sky has
  // zero inverse depth and no parallax.
  for (int j=0; j<2; j++) {
    float depth = textureLod(atlas,u,min(level,1.0)).a;
    vec3 offset = depth<0.0 ? p : relative_to_face(p,u);
    vec3 tangent = (offset-ray*dot(ray,offset))*abs(depth);
    float s = dot(tangent,tangent);
    u = normalize(ray*sqrt(max(0.055,1.0-s)) + tangent*inversesqrt(max(1.0,s)));
  }
  return u;
}

// Apply only to the player's body and windows. A nearby competitor
// can be present in the capture and must never reflect itself.
vec3 on_car(samplerCube atlas, vec3 at, vec3 ray, float level, vec3 fallback) {
  vec3 up = upright[0].xyz;
  vec3 axis = heading[0].xyz;
  vec3 point = at+(eye.xyz-cars[0].xyz);
  float limit = max(abs(dot(point,cross(up,axis)))-upright[0].w,
                    abs(dot(point,axis))-heading[0].w);
  float height = dot(point,up);
  if (limit>=0.21 || height<=0.06 || height>=1.75 || level>=3.0) return fallback;
  float fade = (1.0-smoothstep(0.06,0.21,limit))*smoothstep(0.06,0.18,height)
             * (1.0-smoothstep(2.0,3.0,level));
  vec3 p = at+(eye.xyz-probe_at);
  vec3 direction = converge(atlas,p,ray,level);
  return normalize(mix(fallback,direction,fade));
}
