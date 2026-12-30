// Gather incident light in the cabin. Each voxel stores one constant
// and three first-order coefficients per colour in the car's frame.
uniform vec4 panes[68];
uniform samplerCube mirror;
uniform sampler2DArrayShadow shadows;
uniform vec3 wheel; // seat side, revs, limiter

layout(location = 0) out vec4 red;
layout(location = 1) out vec4 green;
layout(location = 2) out vec4 blue;

void add_ray(vec3 d, vec3 light) {
  vec4 basis = vec4(1.0,d);
  red += light.r*basis;
  green += light.g*basis;
  blue += light.b*basis;
}

void daylight(vec3 p, mat3 frame) {
  vec3 front = rake_normal(screens[0],screens[1],1.0);
  vec3 rear = rake_normal(screens[2],screens[3],-1.0);
  float span = float(textureSize(mirror,0).x);
  for (int i=0;i<68;i++) {
    vec4 pane = panes[i];
    if (pane.w <= 0.0) continue;
    vec3 n = i<18 ? front : i<36 ? rear : normalize(vec3(i<52?-1.0:1.0,-rake.y,0.0));
    vec3 r = pane.xyz-p;
    float d2 = max(0.0001,dot(r,r));
    vec3 d = r*inversesqrt(d2);
    float cosine = clamp(dot(d,n),0.0,1.0);
    // Area of the pane projected onto the unit sphere. Retain a
    // finite solid angle close to the glass and sample the matching
    // angular footprint in the same live cube the paint reflects.
    float omega = cosine * pane.w / (d2 + 0.24*pane.w);
    float mip = 0.5*log2(max(1.0,span*span*0.23*omega));
    vec3 incoming = textureLod(mirror,frame*d,mip).rgb;
    float fresnel = 0.08+0.92*pow(1.0-cosine,5.0);
    float tint = i<18 ? 0.88 : 0.72;
    add_ray(d, min(incoming,vec3(3.0))*(omega*tint*(1.0-fresnel)/PI));
  }
}

void competing_lamps(vec3 p,vec3 world_point,mat3 local_frame) {
  for (int i=1;i<6;i++) {
    vec3 offset = world_point-cars[i].xyz;
    float range = dot(offset,offset);
    if(range>1156.0)continue;
    vec3 forward=heading[i].xyz;
    vec3 up=upright[i].xyz;
    vec3 left=cross(up,forward);
    float x=dot(offset,left), y=dot(offset,up), z=dot(offset,forward);
    vec2 beam=beam_space(i,x,z);
    if(beam.y>0.0) {
      float high = y-lamps[i].y;
      vec2 distance_to_axis = vec2((abs(beam.x)-lamps[i].x)/(0.48+0.38*beam.y),
                                   (high+0.01*beam.y)/(beam.y+0.9));
      float cone = (1.0-smoothstep(0.06,0.18,distance_to_axis.y))
                 * exp(-distance_to_axis.x*distance_to_axis.x);
      float clear=beam_clear(shadows,world_point-eye.xyz,i);
      if (cone*clear<0.005) continue;
      vec3 bulb = forward*((x<0.0 ? mounts[i].y : mounts[i].x)-z) - up*high
                + left*((x<0.0?-lamps[i].x:lamps[i].x)-x);
      vec3 d = local_frame*normalize(bulb);
      float value=transmission(p,d,0.057)*cone*clear*(1.0-smoothstep(20.0,34.0,beam.y));
      add_ray(d,vec3(1.0,0.78,0.49)*value*39.5/(12.0+beam.y*beam.y));
    } else if (z < -tail_reach(i) && range<76.0) {
      float falloff = 1.0-smoothstep(16.0,76.0,range);
      bool stacked = stop_lens[i].x > 0.0;
      int count = stacked && cars[i].w > 0.0001 ? 4 : 2;
      for (int j=0;j<count;j++) {
        int sideIndex = j & 1;
        vec4 lens = j<2 ? vec4(mounts[i].zw,lamps[i].zw) : stop_lens[i];
        float filament = (j<2 ? 0.32 : 0.0) + (j>=2 || !stacked ? 1.7*cars[i].w : 0.0);
        float side = (sideIndex==0 ? lens.z : -lens.z)-x;
        float close = -z-lens[sideIndex];
        vec3 bulb = forward*close + up*(lens.w-y) + left*side;
        vec3 d = local_frame*normalize(bulb);
        float value = transmission(p,d,0.052)*falloff*filament;
        add_ray(d,vec3(1.0,0.025,0.004)*value/(0.6+dot(bulb,bulb)));
        float flux = reversing[i].w;
        if (j<2 && flux > 0.0001 && (j==1 || reversing[i].x>0.0)) {
          vec3 delta = clear_source(i,j)-vec3(x,y,z);
          vec3 src = left*delta.x + up*delta.y + forward*delta.z;
          vec3 ray = local_frame*normalize(src);
          float lamp = transmission(p,ray,0.045)*falloff*flux*smoothstep(0.0,0.26,delta.z);
          add_ray(ray,reverse_colour(flux)*lamp*3.15/(0.6+dot(src,src)));
        }
      }
    }
  }
  if (work_target.w > 0.5 && distance(world_point,work_target.xyz)<27.0) {
    for(int i=0;i<2;i++){
      vec3 bulb=work_lights[i].xyz-world_point;
      vec3 d=local_frame*normalize(bulb);
      float gate = flood_light(shadows,world_point-eye.xyz,i)*transmission(p,d,0.071);
      float power = gate*work_lights[i].w/(1.0+dot(bulb,bulb));
      add_ray(d,work_colour(i)*power/PI);
    }
  }
}

void panel_lamps(vec3 p) {
  // The rally LED bar uses exactly the same fourteen emitters as the
  // binnacle, including the red countdown and the green start signal.
  vec3 center = vec3(-0.405*wheel.x,0.957,0.538);
  for(int i=0;i<14;i++){
    float index = float(i)/13.0;
    vec3 led=shift_light(index,wheel.y,wheel.z);
    vec3 r=center-p;
    r.x -= wheel.x * (float(i)-6.5)*0.011;
    float d2=max(0.00001,dot(r,r));
    vec3 d=r*inversesqrt(d2);
    float facing=max(0.0,0.13*d.y+d.z);
    add_ray(d, led*led*(0.00086*facing/(d2+0.0045)));
  }
}

void main(){
  ivec2 pixel=ivec2(gl_FragCoord.xy);
  ivec3 cell=ivec3(pixel.x%lattice.x,pixel.y,pixel.x/lattice.x);
  vec3 p=mix(floor_corner,roof_corner,vec3(cell)/vec3(lattice-1));
  mat3 frame=chassis_frame();
  red=vec4(0.0);
  green=vec4(0.0);
  blue=vec4(0.0);
  daylight(p,frame);
  competing_lamps(p,cars[0].xyz+frame*p,transpose(frame));
  panel_lamps(p);
}
