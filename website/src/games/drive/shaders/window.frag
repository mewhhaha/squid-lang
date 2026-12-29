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
uniform bool exit_pane;
uniform bool wet_front;
uniform bool wet_rear;
uniform sampler2D backlight;
uniform vec4 blades;
uniform vec4 hatch;
uniform vec4 rear_sweep;
uniform vec4 spindles;
uniform vec4 wiperArms;
uniform vec2 wiperSweep;
uniform mat4 model;
uniform float airflow;
layout(location = 0) out vec4 light;

// Invert the crank motion from rain.sq to find when the rubber
// last passed over this point, on either half of the stroke.
float wiped(vec2 pane, float slot) {
  vec2 p = pane-wiper_pin(spindles,slot);
  // The perpendicular offset of each pressed arm makes its sweep
  // radius longer than the station measured along the strip.
  vec2 arm = wiper_arm(wiperArms,slot);
  float offset = arm.x;
  float r = sqrt(max(0.0,dot(p,p)-offset*offset));
  vec2 ends = mix(blades.xy,blades.zw,slot);
  if (r <= ends.x-0.004 || r > ends.y+0.004) return 0.0;
  float angle = atan(p.x,p.y) - arm.y - atan(offset,r);
  if (abs(angle-wiperSweep.x) > wiperSweep.y) return 0.0;
  float start = 0.045 + 0.91*acos(clamp((wiperSweep.x-angle)/wiperSweep.y,-1.0,1.0))/(2.0*PI);
  float age = min(fract(sweep.z-start),fract(sweep.z+start));
  float swath = smoothstep(ends.x-0.004,ends.x+0.004,r) * (1.0-smoothstep(ends.y-0.004,ends.y+0.004,r));
  return swath * (0.97-0.47*smoothstep(0.0,0.98,age * (0.50+0.50*weather.x)));
}

float rear_clear(vec2 pane, inout float rim) {
  vec4 arm = hatch_linkage(badge.w);
  vec2 p = pane-arm.xy;
  // In the rotating frame the strip lies at x = arm.w. Recover its
  // longitudinal station and subtract the angular offset of that point.
  float r = sqrt(max(0.0,dot(p,p)-arm.w*arm.w));
  float tip = rear_sweep.w;
  if (r <= arm.z-0.004 || r > tip + 0.016) return 0.0;
  float angle = atan(p.x,p.y) - atan(arm.w,r);
  float crank = badge.w == 86.0 ? (angle-0.6295)/0.8605
              : badge.w == 9.0 ? angle/(-0.806) : (angle-0.598)/0.888;
  if (abs(crank) > 1.0) return 0.0;
  float phase = rear_sweep.z;
  float outstroke = HATCH_STROKE * acos(crank)/(2.0*PI);
  float age = min(fract(phase-outstroke),fract(phase-(HATCH_STROKE-outstroke)));
  // A thin rim pushed beyond the tip breaks into beads after the stroke.
  float ridge = abs(r - tip - 0.005 - 0.0017*sin(32.0*angle));
  float beads = 0.5 + 0.5*sin(76.0*angle+sin(angle*31.0)*2.1);
  rim = (1.0-smoothstep(0.001,0.006,ridge)) * max(0.0,1.0-age*3.2+0.42*beads);
  float band = smoothstep(arm.z-0.004,arm.z+0.004,r) * (1.0-smoothstep(tip-0.004,tip+0.004,r));
  return band * (0.97-0.88*smoothstep(0.0,0.76,age * (0.42+0.58*weather.x)));
}

#ifndef LOW_COST
uniform highp sampler2D sharp;

// A non-polarised ray through two faces of soda-lime glass. Snell's law
// sets the path length through the absorbing layer. Sum the internal
// returns separately for s and p polarisation before averaging them.
void plate_light(float cosine, float thickness, out vec3 trans, out vec3 gloss, out vec3 dye) {
  const float eta = 1.52;
  float t = sqrt(1.0-(1.0-cosine*cosine)/(eta*eta));
  vec2 a = vec2(cosine,eta*cosine);
  vec2 b = vec2(eta*t,t);
  vec2 r = (a-b)/(a+b);
  r *= r;
  dye = exp((-thickness/t)*vec3(1.32,0.96,0.87));
  vec2 air = (1.0-r)*(1.0-r);
  vec3 one = dye*air.x/(1.0-r.x*r.x*dye*dye);
  vec3 two = dye*air.y/(1.0-r.y*r.y*dye*dye);
  trans = 0.5*(one+two);
  gloss = 0.5*(r.x*(1.0+dye*one)+r.y*(1.0+dye*two));
}

// Trace between the curved water surface and the parallel faces of
// the pane. Viewed from inside, the flat interface comes first.
vec3 through_pane(vec3 d, vec3 plate, vec3 cap, bool inward, float depth, vec3 reflected, vec3 wet_light) {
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
  return mix(scene*wet_light,reflected,fresnel);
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
  bool traced = inward && !exit_pane && !side && face_local.z > 0.0;
  // Pitch and roll must not make water swim over the windows.
  vec3 plane = normalize(face_local);
  vec3 across = normalize(cross(up,plane));
  vec3 high = cross(plane,across);
  vec2 pane = vec2(dot(local,across),dot(local,high));
  vec2 sample_at = pane + vec2(badge.w*0.119,plane.z*1.35);
  float footprint = max(0.000075,0.42*length(fwidth(pane)));
  // Both screens already carry the varying normal of the curved
  // glass. Only the door windows need a small optical bow here.
  vec3 n = normalize(facing + up * (local.y - 1.07) * 0.18
      + horizontal * (skin.x - 0.5) * (side ? 0.17 : 0.0));
  float far = length(at);
  float near = 1.0 - smoothstep(2.0,10.0,far);
  bool rear = !side && face_local.z < 0.0;
  float clear = 0.0, rim = 0.0;
  bool mapped = false;
  vec4 water = vec4(0);
  float silt = 0.0;
  if (!side && face_local.z > 0.0 && near > 0.0) {
    float x = badge.w==86.0 ? -local.x : local.x;
    vec2 st = vec2(x,dot(local.yz-windscreen.xy,windscreen.zw));
    clear = max(wiped(st,0.0),wiped(st,1.0));
    if (wet_front && (!inward || exit_pane)) {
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
  } else if (rear && near > 0.0) {
    vec2 st = vec2(-local.x,dot(local.yz-hatch.xy,hatch.zw));
    if (rear_sweep.w>0.0) clear = rear_clear(st,rim);
    if (wet_rear) {
      // The pane is traced in the same frame as the rear spindle.
      // Its rising edge points forward and x grows towards the right.
      vec2 uv = st*1000.0/vec2(textureSize(backlight,0)) + vec2(0.5,0);
      water = surface_at(backlight,uv);
      // A second population of small pinned drops catches the sky
      // between runs. Reduce their coverage behind the blade and in
      // a fresh rivulet. All detail stays fixed to the moving pane.
      // Two unrelated deposition scales. Rotate their coordinates
      // and the resulting slopes together. Dense patches of spray
      // break up the regular spacing of the small pinning sites.
      mat2 fine = mat2(0.8,0.6,-0.6,0.8);
      vec2 deposit = textureLod(clouds,st*1.62+0.013*badge.w,2.1).rg;
      vec4 specks = dew(fine*st*1.21+vec2(0.39,0.835),footprint*1.21);
      specks.xy = specks.xy*fine;
      specks.z *= smoothstep(0.22,0.65,deposit.x);
      if (footprint < 0.003) {
        vec4 micro = dew(st*2.17+vec2(-0.281,0.91),footprint*2.17);
        micro.z *= (1.0-smoothstep(0.001,0.003,footprint))*smoothstep(0.32,0.78,deposit.y);
        specks = water_layer(specks,micro);
      }
      specks.z *= (1.0-clear)*(1.0-water.z);
      specks.xy = clamp(specks.xy,vec2(-1),vec2(1));
      water = water_layer(water,specks);
      water.zw *= near;
      silt = 1.0-exp2(-6.8*water.w);
      water.w = silt;
      water.z *= 0.22+0.78*smoothstep(0.022,0.41,length(water.xy));
      horizontal = -model[0].xyz;
      vertical = mat3(model)*vec3(0,hatch.zw);
      mapped = true;
      rim = 0.0;
    }
  }
  float sparkle = near * 0.215 * rim;
  if (near > 0.0 && !traced && !mapped) {
    vec2 track = vec2(-0.987*sign(plane.x),0.16);
    water = side ? side_water(sample_at,footprint,track,airflow,sweep.w) : wet_pane(sample_at,footprint);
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
  // For the two surfaces of the rear plate (n = 1.52), include
  // the first internal reflection and its higher-order returns.
  float fresnel = 0.062 + 0.938 * pow(1.0 - nv, 5.0);
  if (rear) {
    float face = 0.04258+0.95742*pow(1.0-nv,5.0);
    fresnel = 2.0*face/(1.0+face);
  }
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
  if (rear) {
    // The thin printed elements terminate on two vertical bus bars
    // inside the black border. Filter the line widths in screen space.
    vec2 px = max(vec2(0.0001),fwidth(skin));
    float count = badge.w == 86.0 ? 14.0 : 12.0;
    float pitch = (skin.y-0.09)*count/0.82;
    float thread = max(0.012,px.y*count/0.82);
    float band = smoothstep(0.09-px.y,0.09+px.y,edge.y);
    float bus = 1.0-smoothstep(0.0032-px.x,0.0032+px.x,abs(edge.x-0.049));
    float trace = 1.0-smoothstep(0.0,thread,abs(fract(pitch)-0.5));
    float span = smoothstep(0.048-px.x,0.048+px.x,edge.x);
    heater = band*max(trace*span*min(1.0,0.042/thread),0.64*bus*min(1.0,0.005/px.x));
    heater *= 1.0 - smoothstep(4.0,9.0,far);
  }
  float tint = rear ? 0.404 : 0.29;
  float alpha = clamp(tint + fresnel + drops * 0.11 + bead * 0.48,0.18,0.94);
  if (inward) {
    // Reflections of the dark cabin. A camera inside the car already
    // has a dedicated windscreen exposure over the moving picture.
    reflection *= traced ? 0.025 : 0.086;
    alpha = clamp(0.055+0.38*fresnel+bead*0.49+drops*0.037,0.0,0.77);
  }
  vec3 energy = reflection*fresnel;
  #ifndef LOW_COST
  vec3 wet_light = vec3(inward ? 0.94 : 0.66);
  if (near > 0.0 && (!inward || exit_pane)) {
    vec3 trans, gloss, dye;
    plate_light(nv,rear ? 0.27 : side ? 0.184 : 0.146,trans,gloss,dye);
    // Keep broadband transmission in the blend factor. Use the scene
    // copy for the difference between the channels. No second colour
    // target or extra sampler is needed for either pass.
    vec3 scene = texelFetch(sharp,ivec2(gl_FragCoord.xy),0).rgb;
    float fog = clamp(drops*0.11+bead*0.42,0.0,1.0);
    trans *= 1.0-fog;
    energy = mix(energy,gloss*reflection+scene*(trans-trans.r),near);
    alpha = mix(alpha,1.0-trans.r,near);
    wet_light = mix(wet_light,dye*0.956,near);
  }
  #endif
  alpha = mix(alpha,1.0,seal);
  vec3 c = energy/alpha + vec3(0.004,0.011,0.016) + heater * vec3(0.058,0.032,0.016);
  #ifndef LOW_COST
  if (bead > 0.01) {
    vec3 refracted = through_pane(d,plate,cap,inward,depth,reflection,wet_light);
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
    if (rear && !inward) {
      // The drop's lens sees a wider patch of overcast sky than
      // the glass beneath. Use the actual canopy for that glint.
      vec3 lobe = normalize(mix(plate,cap,0.57));
      vec3 centre = reflect(d,lobe);
      vec3 broad = textureLod(mirror,centre,2.4).rgb;
      float rim_weight = smoothstep(0.074,0.46,length(water.xy));
      c += bead*rim_weight*(0.47*broad + 0.22*from_above(up));
    }
    c = mix(c,vec3(0.041,0.026,0.014),silt*0.68);
  }
  light = vec4(mix(c,vec3(0.006),seal), alpha * haze(d,far) * (exit_pane ? near : 1.0));
}
