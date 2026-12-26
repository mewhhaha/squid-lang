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
uniform vec4 blades;
uniform vec4 hatch;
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
  vec2 pane = vec2(side ? local.z : local.x, local.y / max(0.35,vertical.y));
  // A slight bow across the windows keeps the reflected crowns from
  // all moving at once as the car pitches and rolls.
  vec3 n = normalize(facing + up * (local.y - 1.07) * 0.36
      + horizontal * (skin.x - 0.5) * (side ? 0.17 : 0.31));
  float far = length(at);
  float near = 1.0 - smoothstep(2.0,10.0,far);
  float clear = 0.0, rim = 0.0;
  if (!side && face_local.z > 0.0 && near > 0.0) {
    float x = badge.w==86.0 ? -local.x : local.x;
    vec2 st = vec2(x,dot(local.yz-windscreen.xy,windscreen.zw));
    clear = max(wiped(st,0.0),wiped(st,1.0));
  } else if (!side && face_local.z < 0.0 && hatch.x > 0.0 && near > 0.0) {
    clear = rear_clear(vec2(-local.x,dot(local.yz-hatch.xy,hatch.zw)),rim);
  }
  float bead = 0.0;
  float sparkle = near * 0.215 * rim;
  if (near > 0.0 && !traced) {
    // Surface tension pins small beads to the glass. The larger drops
    // creep down separate runs and leave a thin trailing edge.
    vec2 grid = pane * vec2(37.0,26.0);
    float lane = hash12(vec2(floor(grid.x),4.3));
    grid.y += eye.w * (0.32 + lane * 0.71) * step(0.81,lane);
    vec2 index = floor(grid);
    float amount = hash12(index + 0.35);
    vec2 st = fract(grid) - 0.22 - 0.56 * vec2(hash12(index),hash12(index+2.17));
    float fresh = smoothstep(0.0,1.0,weather.x * 0.69 + amount - 0.51);
    float dropRadius = 0.034 + 0.097 * amount * amount;
    vec2 q = st * vec2(1.0, 1.31 - 0.49 * smoothstep(0.79,1.0,amount));
    q.x += q.y * q.y * 0.38;
    float px = max(0.02, length(fwidth(pane)) * 11.0);
    float footprint = 1.0 - smoothstep(dropRadius-px,dropRadius+px,length(q));
    bead = near * (0.19+0.81*fresh) * (1.0-clear) * footprint * smoothstep(0.1,0.84,amount) * min(1.0,dropRadius/px);
    vec2 slope = q / dropRadius;
    n = normalize(n + bead * (horizontal * slope.x + vertical * slope.y));
    sparkle += bead * smoothstep(0.0,0.77,-slope.y) * 0.67;
  }
  float nv = clamp(abs(dot(n,d)), 0.0, 1.0);
  float fresnel = 0.062 + 0.938 * pow(1.0 - nv, 5.0);
  float drops = texture(clouds, skin * vec2(5.2, 1.3)).r * (1.0-0.74*clear) * (0.57+0.43*weather.x);
  vec3 reflection = textureLod(mirror, reflect(d,n), 0.28 + drops * 0.84 + bead * 0.65).rgb;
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
  c += sparkle * vec3(0.33,0.41,0.54);
  light = vec4(mix(c,vec3(0.006),seal), alpha * haze(d,far));
}
