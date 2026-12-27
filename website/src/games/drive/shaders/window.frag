// Forward glass over the lit cockpit. Test the opaque depth before
// blending so a pillar or the rear wiper hides the glass behind it.
in vec3 at;
in vec3 local;
in vec3 facing;
in vec3 face_local;
in vec2 skin;
uniform samplerCube mirror;
uniform sampler2DArrayShadow shadows;
uniform highp sampler2D depths;
uniform sampler2D clouds;
uniform vec4 badge;
uniform vec4 sweep;
uniform vec4 windscreen;
uniform bool wet_front;
uniform vec4 blades;
uniform vec4 hatch;
uniform mat4 model;
uniform float airflow;
layout(location = 0) out vec4 light;

// Invert the crank motion from rain.sq to find when the rubber
// last passed over this point, on either half of the stroke.
float wiped(vec2 pane, float slot) {
  vec2 p = pane-wiper_pin(slot);
  float r = length(p);
  vec2 ends = mix(blades.xy,blades.zw,slot);
  if (r <= ends.x-0.004 || r > ends.y+0.004) return 0.0;
  float angle = atan(p.x,p.y);
  if (angle < -1.51 || angle > 0.258) return 0.0;
  float start = 0.045 + 0.91*acos(clamp(-(angle+0.626)/0.884,-1.0,1.0))/(2.0*PI);
  float age = min(fract(sweep.z-start),fract(sweep.z+start));
  float swath = smoothstep(ends.x-0.004,ends.x+0.004,r) * (1.0-smoothstep(ends.y-0.004,ends.y+0.004,r));
  return swath * (0.97-0.47*smoothstep(0.0,0.98,age * (0.50+0.50*weather.x)));
}

float rear_clear(vec2 pane, inout float rim) {
  vec2 p = pane-HATCH_PIN;
  float r = length(p);
  float tip = badge.w == 86.0 ? 0.565 : 0.493;
  if (r <= 0.075 || r > tip + 0.016) return 0.0;
  float angle = atan(p.x,p.y);
  if (abs(angle) > HATCH_SPAN) return 0.0;
  float phase = hatch_phase(eye.w,badge.w);
  float outstroke = HATCH_STROKE * acos(clamp(-angle/HATCH_SPAN,-1.0,1.0))/(2.0*PI);
  float age = min(fract(phase-outstroke),fract(phase-(HATCH_STROKE-outstroke)));
  // A thin rim pushed beyond the tip breaks into beads after the stroke.
  float ridge = abs(r - tip - 0.005 - 0.0017*sin(32.0*angle));
  float beads = 0.5 + 0.5*sin(76.0*angle+sin(angle*31.0)*2.1);
  rim = (1.0-smoothstep(0.001,0.006,ridge)) * max(0.0,1.0-age*3.2+0.42*beads);
  float band = smoothstep(0.075,0.083,r) * (1.0-smoothstep(tip-0.004,tip+0.004,r));
  return band * (0.97-0.88*smoothstep(0.0,0.76,age * (0.42+0.58*weather.x)));
}

#ifndef LOW_COST
uniform highp sampler2D sharp;

// Trace between the curved water surface and the parallel faces of
// the pane. Viewed from inside, the flat interface comes first.
vec3 through_pane(vec3 d, vec3 plate, vec3 cap, bool inward, float depth, vec3 reflected) {
  vec3 entry = inward ? -plate : cap;
  vec3 exit_face = inward ? -cap : plate;
  vec3 wet = refract(d,entry,1.0/1.333);
  vec3 ray = refract(wet,exit_face,1.333);
  if (dot(d,entry)>=0.0 || dot(wet,exit_face)>=0.0 || dot(ray,ray)<0.1) return reflected;
  // Meet the opaque scene at the depth behind the glass. Keep the
  // ray local and reject anything in front, such as a wiper arm.
  vec2 pixels = vec2(textureSize(sharp,0));
  vec2 ndc = 2.0*gl_FragCoord.xy/pixels-1.0;
  vec4 back = unlens*vec4(ndc,2.0*depth-1.0,1.0);
  float gap = clamp(length(back.xyz)/max(0.00001,back.w)-length(at),0.0,0.65);
  vec4 projected = lens*vec4(at+ray*gap,1.0);
  vec2 shift = (projected.xy/max(0.01,projected.w)-ndc)*0.5*pixels;
  shift *= min(1.0,0.030*pixels.y/max(0.01,length(shift)));
  vec2 sample_uv = (gl_FragCoord.xy+shift)/pixels;
  if (textureLod(depths,sample_uv,0.0).r < gl_FragCoord.z)
    sample_uv = gl_FragCoord.xy/pixels;
  vec3 scene = textureLod(sharp,sample_uv,0.0).rgb;
  float incidence = clamp(-dot(d,entry),0.0,1.0);
  float fresnel = 0.035 + 0.965*pow(1.0-incidence,5.0);
  return mix(scene*(inward?0.94:0.66),reflected,fresnel);
}
#endif

void main() {
  float depth = texelFetch(depths, ivec2(gl_FragCoord.xy), 0).r;
  if (gl_FragCoord.z > depth + 0.000001) discard;
  vec3 d = normalize(at);
  vec3 up = vec3(0,1,0);
  vec3 horizontal = normalize(cross(up,facing));
  vec3 vertical = normalize(cross(facing,horizontal));
  bool side = abs(face_local.x) > 0.7;
  bool inward = !gl_FrontFacing;
  bool traced = inward && !side && face_local.z > 0.0;
  // Pitch and roll must not make water swim over the windows.
  vec3 plane = normalize(face_local);
  vec3 across = normalize(cross(up,plane));
  vec3 high = cross(plane,across);
  vec2 pane = vec2(dot(local,across),dot(local,high));
  vec2 sample_at = pane + vec2(badge.w*0.119,plane.z*1.35);
  float footprint = max(0.000075,0.42*length(fwidth(pane)));
  // A slight bow across the windows keeps the reflected crowns from
  // all moving at once as the car pitches and rolls.
  vec3 n = normalize(facing + up * (local.y - 1.07) * 0.36
      + horizontal * (skin.x - 0.5) * (side ? 0.17 : 0.31));
  float far = length(at);
  float near = 1.0 - smoothstep(2.0,10.0,far);
  float clear = 0.0, rim = 0.0;
  bool mapped = false;
  vec4 water = vec4(0);
  float silt = 0.0;
  if (!side && face_local.z > 0.0 && near > 0.0) {
    float x = badge.w==86.0 ? -local.x : local.x;
    vec2 st = vec2(x,dot(local.yz-windscreen.xy,windscreen.zw));
    clear = max(wiped(st,0.0),wiped(st,1.0));
    if (wet_front && !inward) {
      // The grid is in millimetres. Positive u runs towards the
      // driver. Recover the slope in the rotating chassis frame.
      vec2 uv = st*1000.0/vec2(textureSize(droplets,0)) + vec2(0.5,0);
      water = film_sample(uv);
      if (badge.w==86.0) water.x = -water.x;
      water.zw *= near;
      // A film with parallel faces bends the light only at its edges.
      // Let the base reflection show through the flat middle of a trail.
      silt = 1.0-exp2(-6.8*water.w);
      water.w = silt;
      water.z *= 0.22+0.78*smoothstep(0.022,0.41,length(water.xy));
      horizontal = model[0].xyz;
      vertical = mat3(model)*vec3(0,windscreen.zw);
      mapped = true;
    }
  } else if (!side && face_local.z < 0.0 && hatch.x > 0.0 && near > 0.0) {
    clear = rear_clear(vec2(-local.x,dot(local.yz-hatch.xy,hatch.zw)),rim);
  }
  float sparkle = near * 0.215 * rim;
  if (near > 0.0 && !traced && !mapped) {
    water = wet_pane(sample_at,footprint);
    if (side) {
      // Airflow pulls long runs towards the rear. Integrate the
      // forward travel so braking cannot jump a streak backwards.
      float way = -sign(plane.x);
      vec2 track = vec2(0.987*way,0.16);
      vec2 normal = vec2(-track.y,track.x);
      vec2 path = vec2(dot(sample_at,normal),dot(sample_at,track));
      vec4 run = runnel(path,footprint,0.0043*sweep.w);
      run.zw *= smoothstep(2.0,13.0,airflow);
      run.xy = normal*run.x+track*run.y;
      water = water_layer(water,run);
    }
    water.zw *= near * (1.0-clear);
    water.xy = clamp(water.xy,vec2(-1),vec2(1));
  }
  float bead = water.z;
  vec3 bulge = horizontal*water.x + vertical*water.y;
  vec3 plate = n;
  vec3 cap = normalize(n+bulge*1.24);
  n = normalize(mix(n,cap,bead));
  sparkle += bead*smoothstep(0.19,0.82,-water.y)*(0.12+0.27*weather.z);
  float nv = clamp(abs(dot(n,d)), 0.0, 1.0);
  float fresnel = 0.062 + 0.938 * pow(1.0 - nv, 5.0);
  float drops = texture(clouds, skin * vec2(5.2, 1.3)).r * (1.0-0.74*clear) * (0.57+0.43*weather.x);
  vec3 outgoing = reflect(d,n);
  float level = 0.28 + drops*0.84 + bead*0.83 + water.w*0.74;
  vec3 direction = on_car(mirror,at,outgoing,level,outgoing);
  vec3 reflection = textureLod(mirror,direction,level).rgb;
  if (!inward && work_target.w > 0.5) {
    vec3 ray = reflect(d,n);
    for(int i=0;i<2;i++) {
      vec3 to = work_lights[i].xyz-eye.xyz-at;
      float t = dot(to,ray);
      if (t <= 0.0 || dot(to,n) <= 0.0) continue;
      vec3 miss = to - ray*t;
      float width = 0.24+t*(0.012+0.053*drops);
      float match = 0.21*width/(width*width+dot(miss,miss));
      if (match < 0.008) continue;
      float gate = flood_light(shadows,at+n*0.02,i);
      reflection += work_colour(i) * (gate*work_lights[i].w*match*match);
    }
  }
  vec2 edge = min(skin, 1.0 - skin);
  float seal = side ? 0.0 : 1.0 - smoothstep(0.014, 0.032, min(edge.x,edge.y));
  float heater = 0.0;
  if (!side && face_local.z < 0.0) {
    float pitch = local.y * (badge.w == 86.0 ? 35.0 : 24.0);
    float px = max(0.014,fwidth(pitch));
    heater = (1.0 - smoothstep(0.0,px,abs(fract(pitch) - 0.5)))
       * min(1.0,0.059/px) * (1.0 - smoothstep(4.0, 9.0, far));
  }
  float alpha = mix(clamp(0.29 + fresnel + drops * 0.11 + bead * 0.48,0.18,0.94),1.0,seal);
  if (inward) {
    // Interior reflections are limited by the dark cabin. The front
    // screen uses the actual wiped rain film in the final lens pass.
    reflection *= traced ? 0.025 : 0.086;
    alpha = mix(clamp(0.055+0.38*fresnel+bead*0.49+drops*0.037,0.0,0.77),1.0,seal);
  }
  vec3 c = reflection * (fresnel / alpha) + vec3(0.004,0.011,0.016) + heater * vec3(0.058,0.032,0.016);
  #ifndef LOW_COST
  if (bead > 0.01) {
    vec3 refracted = through_pane(d,plate,cap,inward,depth,reflection);
    float cover = mix(alpha,1.0,bead);
    c = mix(c*alpha,refracted,bead)/cover;
    alpha = cover;
  }
  #endif
  c += sparkle * vec3(0.33,0.41,0.54);
  if (mapped && bead > 0.01) {
    // At the rolled edge a pixel covers a range of surface normals.
    // Include the skylight reflected by the upper part of that lobe.
    vec3 bounced = reflect(d,cap);
    vec3 sky = normalize(up+0.29*sun.xyz);
    float upward = smoothstep(0.45,0.995,dot(bounced,sky));
    float lip = smoothstep(0.012,0.38,dot(water.xy,water.xy));
    c += from_above(up)*(bead*lip*(0.050+0.34*upward*upward));
    c = mix(c,vec3(0.041,0.026,0.014),silt*0.68);
  }
  light = vec4(mix(c,vec3(0.006),seal), alpha * haze(d,far));
}
