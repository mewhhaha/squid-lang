// Project a tight rectangle around each pair of lamps. The fragment
// pass only marches through the part of its cone in front of the road.
out vec2 uv;
flat out int vehicle;
flat out vec3 source;
flat out mat3 axes;
flat out vec4 slope;
flat out vec3 limits;

void main() {
  vehicle = gl_InstanceID < 12 ? gl_InstanceID / 2 : gl_InstanceID-6;
  float fade, span;
  if (vehicle >= 6) {
    vec4 lamp = work_lights[vehicle-6];
    source = lamp.xyz - eye.xyz;
    vec3 axis = normalize(work_target.xyz-lamp.xyz);
    vec3 left = normalize(vec3(axis.z,0,-axis.x));
    axes = mat3(left,cross(axis,left),axis);
    slope = vec4(0.0,0.0,0.89,0.62);
    span = 23.0;
    fade = 1.0 - smoothstep(52.0,71.0,distance(eye.xyz,work_target.xyz));
    limits = vec3(0.0,span,lamp.w*fade);
  } else {
    int car = vehicle;
    bool front = (gl_InstanceID & 1) == 0;
    vec3 axis = heading[car].xyz;
    vec3 up = upright[car].xyz;
    vec3 left = cross(up,axis);
    vec2 lamp = front ? lamps[car].xy : lamps[car].zw;
    float reach = front ? 0.5*(mounts[car].x+mounts[car].y) : -tail_reach(car);
    // The broad shaft in mist uses one centre per cluster. Follow
    // the two filaments' light output as the lower bulb warms.
    if (!front && stop_lens[car].x > 0.0) {
      vec4 lower = stop_lens[car];
      float stop = 0.925*cars[car].w;
      float share = stop/(0.075+stop);
      reach = mix(reach,-0.5*(lower.x+lower.y),share);
      lamp = mix(lamp,lower.zw,share);
    }
    source = cars[car].xyz - eye.xyz + axis * reach + up * lamp.y;
    vec3 aim = front ? beam_axis(car,axis,left) : -axis;
    axes = mat3(cross(up,aim),up,aim);
    // Half-widths at the glass, horizontal and vertical spread per metre.
    slope = front ? vec4(1.54,0.354,0.81,0.33) : vec4(1.0,0.42,0.72,0.61);
    span = front ? (car==0 ? 46.0 : 34.0) : 5.4;
    float power = front ? 1.0 : 0.075 + 0.925*cars[car].w;
    fade = 1.0 - smoothstep(front ? 46.0 : 24.0, front ? 73.0 : 41.0, length(source));
    limits = vec3(front ? lens_offset(car) : lamp.x, span, power * fade);
  }
  uv = vec2(0.5);
  gl_Position = vec4(3,3,3,1);
  if (fade <= 0.0) return;

  // The projection of a cone that crosses the eye plane is bounded
  // by its forward corners and the intersections of the twelve edges
  // with that plane. This keeps lamps beside us off most of the screen.
  vec2 low = vec2(1.0), high = vec2(-1.0);
  vec3 corners[8];
  const float clip_at = 0.0001;
  for (int i=0;i<8;i++) {
    vec2 side = vec2(i&1,(i>>1)&1)*2.0-1.0;
    float z = float(i>>2)*span;
    vec2 offset = (slope.xy+slope.zw*z)*side;
    if (vehicle < 6 && limits.y > 6.0) offset.y -= DIPPED_DROP*z;
    vec3 q = (lens*vec4(source+axes*vec3(offset,z),1.0)).xyw;
    corners[i] = q;
    if (q.z >= clip_at) {
      low = min(low,q.xy/q.z);
      high = max(high,q.xy/q.z);
    }
    for (int step_by = 1; step_by <= 4; step_by *= 2) {
      if ((i & step_by) == 0) continue;
      vec3 r = corners[i-step_by];
      if ((r.z < clip_at) == (q.z < clip_at)) continue;
      vec2 p = mix(r.xy,q.xy,(clip_at-r.z)/(q.z-r.z))/clip_at;
      low = min(low,p);
      high = max(high,p);
    }
  }
  if (any(greaterThanEqual(low,high))) return;
  vec2 corner = vec2(gl_VertexID%2,gl_VertexID/2);
  vec2 xy = mix(max(low,-1.0),min(high,1.0),corner);
  uv = xy*0.5+0.5;
  gl_Position = vec4(xy,0,1);
}
