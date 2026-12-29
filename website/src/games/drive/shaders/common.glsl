precision highp float;
precision highp int;
precision highp sampler2DShadow;
precision highp sampler2DArrayShadow;
precision highp sampler2DArray;
precision highp samplerCube;

// Every place is measured from the eye, or a car a kilometre away would shiver.
layout(std140) uniform Frame {
  mat4 lens;        // to the screen, with this frame's nudge
  mat4 unlens;      // and back
  mat4 lens_still;  // the same without the nudge
  mat4 lens_before; // where the last frame saw it
  mat4 sun_lens[3];
  vec4 eye;         // w: seconds
  vec4 sun;         // w: frame number
  vec4 size;
  vec4 reach;       // radius of each ring of shadow; w: length of a frame
  vec4 mood;        // wetness, probe levels, blur, exposure
  vec3 probe_at;
  float start_lights;
  vec4 glow[9];     // light from the whole sky, as nine harmonics
  vec4 cars[6];     // centre between axles, braking
  vec4 heading[6];  // direction, distance to nose
  vec4 lamps[6];    // half spacing and height for the head and tail lamps
  vec4 upright[6];  // body up including suspension roll, half width
  mat4 beam_lens;
  vec4 weather;     // rainfall, cloud cover, skylight and mist
  mat4 other_beams[5];
  vec4 work_lights[2];
  vec4 work_target;
  mat4 work_lens[2];
  vec4 mounts[6];  // axial reach of left, right lenses at front and rear
  vec4 captured[6]; // world origin when each reflection face was drawn
  vec4 probe_plane; // road normal, height of the probe above the road
  vec4 capture_cars[90]; // per face, five rival centres, headings and up vectors
  vec4 reversing[6];  // signed spacing, height, original reach, reversing filament output
  vec4 clear_lens[6]; // current L/R reach and the lens half-width and height
  vec4 buckets;   // sine and cosine of remaining travel, now and before
  vec4 pod_axis;     // height, reach, dipped light output, motor clock
};

mat3 chassis_frame() {
  vec3 up = upright[0].xyz;
  vec3 axis = heading[0].xyz;
  return mat3(cross(up,axis),up,axis);
}

const float PI = 3.14159265;
const vec3 CLEAR_SUN = vec3(1.0, 0.82, 0.59) * 2.9;
float sun_strength(float cover) {
  return 1.12 - 0.96 * smoothstep(0.23,0.93,cover);
}
#define SUN (CLEAR_SUN * sun_strength(weather.y))

// Sample the same travelling wave trains as rain.cover in the guest.
// The floor of the valley may still be in deep shade while the next
// corner is catching the sun. Near the player use the exact reading.
float cloud_at(vec2 world) {
  float t = eye.w * (2.0 * PI / 1000.0);
  vec3 phase = vec3(dot(world,vec2(0.0105,0.0085)),
                    dot(world,vec2(-0.0071,0.0178)),
                    dot(world,vec2(0.014,-0.023)));
  phase += vec3(-3.0,7.0,-11.0) * t + vec3(1.47262,0.19635,1.76715);
  return clamp(0.50 + dot(vec3(0.264,0.184,0.120),sin(phase)),0.0,1.0);
}
vec3 direct_at(vec3 world) {
#ifdef LOW_COST
  return SUN;
#else
  float dist = length(world.xz - cars[0].xz);
  float veil = mix(weather.y,cloud_at(world.xz),smoothstep(3.0,36.0,dist));
  return CLEAR_SUN * sun_strength(veil);
#endif
}
vec3 diffuse_sky() {
  return weather.z * mix(vec3(1.0),vec3(0.92,0.99,1.07),weather.y*weather.y);
}

// Project the moving veil over the panorama. The patch in the line
// of the sun casts the shadow directly below the viewer. Compress
// distant rays towards the horizon and preserve the high cloud detail.
vec3 under_clouds(vec3 clear, vec3 ray) {
  vec2 slope = ray.xz/max(0.13,ray.y) - sun.xz/max(0.13,sun.y);
  vec2 q = eye.xz + slope * (138.0 / (1.0 + 0.15*length(slope)));
  float mask = smoothstep(0.17,0.94,cloud_at(q));
  float over = mix(weather.y * weather.y,mask,smoothstep(0.04,0.20,ray.y));
  vec3 sky = clear * diffuse_sky();
  vec3 dark = sky * vec3(0.34,0.40,0.49) + vec3(0.074,0.086,0.10);
  // Under an overcast the zenith is brighter than the bank of cloud
  // at the horizon. Keep this gradient in the view and all six faces
  // of the probe, including the sky between the crowns.
  float up = max(0.0,ray.y);
  float luminance = 1.0 + up*(1.15+0.85*mask);
  return luminance * mix(sky, dark, over * 0.92);
}

// Front wiper pivots in metres from the lower middle of the glass.
// The horizontal coordinate is positive towards the driver.
vec2 wiper_pin(vec4 spindles,float slot) {
  return 0.001*mix(spindles.xy,spindles.zw,slot);
}

// The passenger arms on the Escort, Golf and 205 park a few degrees
// higher on the spindle. Match the rubber in rain.linkage.
float mounting_angle(float number, float slot) {
  if (slot >= 0.25) return 0.0;
  if (number == 18.0) return 0.162;
  if (number == 9.0) return 0.056;
  return number == 21.0 ? 0.060 : 0.0;
}

// Rear blade in pane coordinates. The motor angles come from rain.sq.
const float HATCH_STROKE = 0.39;
// Pivot, first station along the strip and its perpendicular offset.
vec4 hatch_linkage(float number) {
  if (number == 86.0) return vec4(-0.235,-0.006,0.282,-0.088);
  if (number == 9.0) return vec4(-0.082,0.014,0.125,0.0);
  return vec4(-0.096,-0.008,0.200,-0.126);
}

float hash12(vec2 p) {
  vec3 q = fract(vec3(p.xyx) * 0.1031);
  q += dot(q, q.yzx + 33.33);
  return fract((q.x + q.y) * q.z);
}
// Evenly scattered from pixel to pixel, and from frame to frame.
float scatter(vec2 pixel, float turn) {
  pixel += mod(turn, 64.0) * 5.588238;
  return fract(52.9829189 * fract(0.06711056 * pixel.x + 0.00583715 * pixel.y));
}
vec2 fold(vec3 n) {
  n /= abs(n.x) + abs(n.y) + abs(n.z);
  return n.y >= 0.0 ? n.xz : (1.0 - abs(n.zx)) * vec2(n.x >= 0.0 ? 1.0 : -1.0, n.z >= 0.0 ? 1.0 : -1.0);
}
vec3 unfold(vec2 e) {
  vec3 n = vec3(e.x, 1.0 - abs(e.x) - abs(e.y), e.y);
  if (n.y < 0.0) n.xz = (1.0 - abs(n.zx)) * vec2(n.x >= 0.0 ? 1.0 : -1.0, n.z >= 0.0 ? 1.0 : -1.0);
  return normalize(n);
}
vec3 from_above(vec3 n) {
  return diffuse_sky() * max(vec3(0.0),
    glow[0].rgb + glow[1].rgb * n.y + glow[2].rgb * n.z + glow[3].rgb * n.x + glow[4].rgb * (n.x * n.y)
    + glow[5].rgb * (n.y * n.z) + glow[6].rgb * (3.0 * n.z * n.z - 1.0) + glow[7].rgb * (n.x * n.z)
    + glow[8].rgb * (n.x * n.x - n.y * n.y));
}
// land.chart stores height and the upper boundary of terrain shadow
// at grid corners six metres apart. The first corner is texel centre 0.5.
vec2 terrain_uv(vec2 world) { return (world+1536.0+3.0)/3072.0; }
// The haze: thick in the valley, thin above it. x: how much light gets through.
float haze(vec3 to, float far) {
  float drop = 1.0 / 45.0;
  float slope = to.y * drop;
  float mist = 0.011 * weather.w * exp(-max(eye.y - 14.0, 0.0) * 0.009);
  float run = abs(slope * far) > 1.0e-4 ? (1.0 - exp(-slope * far)) / slope : far;
  // A low wet layer fills the valley. High rays break out of it
  // into much clearer air. Low rays still vanish in the trees.
  float high = smoothstep(25.0,210.0,to.y * far) * smoothstep(210.0,1650.0,far);
  float dry = 0.0011 * min(far,210.0) + 0.000115 * max(0.0,far - 210.0);
  return exp(-mist * max(run,0.0) * (1.0 - 0.42*high) - mix(0.0011*far,dry,high));
}

// The same low bank of haze is visible in the windscreen, the paint
// and the rear-view mirror. Avoid a zero horizon ray at the zenith.
vec3 valley_colour(vec3 d, float far, samplerCube heaven) {
  float mu = dot(d,sun.xyz);
  // The valley haze takes its colour from just above the horizon.
  vec3 sky = diffuse_sky() * textureLod(heaven, normalize(vec3(d.x, max(1.0e-5,0.07 * length(d.xz)), d.z)), 5.0).rgb;
  // Away from a low sun that part of the sky is mauve, not green.
  float grey = dot(sky, vec3(0.2126, 0.7152, 0.0722));
  sky = mix(grey * mix(vec3(0.92, 0.94, 1.20), vec3(1.16, 0.97, 0.76), smoothstep(-0.2, 0.7, mu)), sky, smoothstep(0.5, 0.95, mu));
  return sky * mix(vec3(0.19,0.24,0.28), vec3(0.66), smoothstep(65.0, 370.0, far));
}

// Vapour drifts along the valley with the rain. Fold in height so
// the horizontal section changes through a column. Both layers move
// by whole texture periods every 1000 seconds, including at a replay cut.
float vapour(sampler2D clouds, vec3 w, float above) {
  if (above > 7.0 || above < -3.0) return 0.0;
  vec2 drift = eye.w * vec2(-0.006,0.003);
  vec2 st = w.xz / 192.0 + drift + w.y*vec2(-0.012,0.006);
  vec2 swirl = textureLod(clouds,st,0.85).rg;
#ifdef LOW_COST
  float billow = swirl.y;
#else
  vec2 fine = w.xz / 56.0 + 4.0*drift + w.y*vec2(0.028,-0.032);
  float billow = textureLod(clouds,fine+0.092*swirl,1.35).b;
#endif
  float ceiling = 1.15+2.17*swirl.y + (billow-0.5)*2.31;
  float layer = (1.0-smoothstep(ceiling-1.6,ceiling+1.85,above))*smoothstep(-3.0,-0.1,above);
  float patchiness = 0.73*swirl.x+0.27*billow;
  return layer*smoothstep(0.51,0.82,patchiness);
}

// Sample two overlapping layers of stratus above the pass.
// Their positions and lighting agree on both sides of a skyline and
// in the mirrors. All layers drift a whole number of tiles per 1000 s.
vec3 stratus(vec3 beyond, vec3 sky, vec3 ray, float dist, sampler2D cloud) {
  float top = eye.y + ray.y * dist;
  if (ray.y <= 0.02 || top <= 130.0) return beyond;
  vec2 slope = ray.xz / max(ray.y,0.07);
  vec2 drift = eye.w * vec2(-0.001,0.001);
  vec2 lo = (eye.xz + slope * (285.0 - eye.y)) / 2400.0 + drift;
  vec2 hi = (eye.xz + slope * (490.0 - eye.y)) / 2400.0 + drift;
  vec2 lower = textureLod(cloud,lo,0.4).rg;
  vec2 upper = textureLod(cloud,hi,0.6).rg;
  float tendrils = textureLod(cloud,5.0*lo+0.29*upper,0.2).g;
  float bottom = smoothstep(0.35,0.78,dot(lower,vec2(0.61,0.20)) + 0.19*tendrils);
  float veil = smoothstep(0.30,0.76,dot(upper,vec2(0.53,0.34)) + 0.13*lower.y);
  float column = (0.08 + 0.77*bottom) * smoothstep(130.0,430.0,top)
               + (0.16 + 1.21*veil) * smoothstep(300.0,680.0,top);
  float path = smoothstep(0.02,0.14,ray.y) / max(ray.y,0.25);
  float direct = exp(-column * (0.90 + 0.65*weather.y) * path);
  vec3 air = sky * (0.93-0.18*bottom) + diffuse_sky()*vec3(0.012,0.015,0.020);
  return mix(air,beyond,direct);
}

// The valley catches a warm horizon glow. Higher up the colour of
// the air follows the cloud overhead in the direction of this ray.
vec3 ridge_light(vec3 c, vec3 fog, float through, vec3 ray, float dist, samplerCube dome, sampler2D cloud) {
  float top = eye.y + ray.y * dist;
  if (top <= 130.0 || ray.y <= 0.02) return mix(fog,c,through);
  vec3 sky = under_clouds(textureLod(dome,ray,0.0).rgb,ray);
  vec3 aerial = mix(fog,0.49*sky,smoothstep(130.0,470.0,top)*smoothstep(0.04,0.21,ray.y));
  return stratus(mix(aerial,c,through),sky,ray,dist,cloud);
}

// The meter stores the adapted lens setting in stops. Apply
// manual compensation separately, after the eye has adjusted.
float lens_gain(highp sampler2D meter) {
  return exp2(texelFetch(meter,ivec2(0),0).r);
}

// Retain Stephen Hill's ACES colour transforms. Between them use
// a curve through black with extra contrast in the lower midtones.
// Its slope falls smoothly to zero as the exposure approaches white.
vec3 film(vec3 c) {
  c = max(c,0.0);
  c = mat3(0.59719, 0.07600, 0.02840, 0.35458, 0.90834, 0.13383, 0.04823, 0.01566, 0.83777) * c;
  c = c*c/(c*(c+0.356)+0.085);
  return clamp(mat3(1.60475, -0.10208, -0.00327, -0.53108, 1.10813, -0.07276, -0.07367, -0.00605, 1.07602) * c, 0.0, 1.0);
}

// The trimmed ends of a halogen beam dim before the shadow camera
// runs out of coverage. Work in the beam's own angular coordinates.
// At a lens height of 0.65 m the lower skirt reaches full strength
// about two metres ahead. Both slope and intensity vanish at the edge.
float beam_skirt(vec2 angle) {
  vec2 crop = smoothstep(vec2(0.66,0.49), vec2(0.994), abs(angle));
  return (1.0-crop.x)*(1.0-crop.y);
}

// Keep both sources through the overlap. Normalise by the amount that
// one lamp contributes on the other's axis. At long range each supplies
// half the light. Near the nose the two patches stay distinct.
vec2 beam_lobes(float across, float offset, float spread) {
  vec2 d = (across - vec2(offset,-offset)) / spread;
  return exp(-d*d);
}
float beam_blend(float offset, float spread) {
  float separation = 2.0 * offset / spread;
  return 1.0 / (1.0 + exp(-separation*separation));
}
vec2 paired_beams(float across, float offset, float spread) {
  return beam_lobes(across,offset,spread)*beam_blend(offset,spread);
}

// The same dipped fan and hot spots illuminate the road and the
// airborne droplets. Dimensions are axial distances from the glass.
// Shift a growing half-height of 0.33 z down by 0.16 z. Both
// the projected corners and the ray clip use this same centre.
// The two sides then enclose the +0.17 and -0.49 slopes below.
const float DIPPED_DROP = 0.16;
float dipped_spread(float z) { return z*0.38 + 0.48; }

float dipped_limit(float y, float z) {
  return (1.0 - smoothstep(0.06,0.18,(y + 0.01*z)/(z + 0.9)))
       * smoothstep(-0.49,-0.17,y/(z + 1.2));
}

vec2 dipped_flux(vec3 p, float reach, float spread, vec2 lobes) {
  vec2 wide = lobes*beam_blend(reach,spread);
  float high = (p.y + p.z*0.042)/(p.z + 0.6);
  vec2 focus = paired_beams(p.x,reach,spread*0.27735);
  return (67.0*wide + 165.0*exp(-110.0*high*high)*focus)/(12.0+p.z*p.z);
}

float dipped_range(int car, float z) {
  return car == 0 ? 1.0 : 0.59*(1.0 - smoothstep(20.0,34.0,z));
}
// Keep comparison filtering inside each car's part of depth layer
// three. Tile extents match beamTile in view.ts, even with a 512 map.
float beam_clear(sampler2DArrayShadow maps, vec3 point, int car) {
  vec4 q = car == 0 ? beam_lens * vec4(point, 1.0) : other_beams[max(0,car-1)] * vec4(point,1.0);
  vec3 u = q.xyz / max(q.w, 0.01) * 0.5 + 0.5;
  if (q.w < 0.28 || any(greaterThan(abs(u.xy - 0.5), vec2(0.5)))) return 0.0;
  float side = float(textureSize(maps,0).x);
  vec2 size = vec2(side,side*0.5);
  vec2 base = vec2(0.0);
  if (car>0) {
    size=vec2(side*0.5,floor(side/6.0));
    base=vec2(0.0,side*0.5)+size*vec2((car-1)%2,(car-1)/2);
  }
  vec2 st = (base + clamp(u.xy*size,vec2(0.51),size-0.51))/side;
  float bias = car==0 ? 0.00026 : 0.00044;
  float clear = texture(maps, vec4(st,3.0,u.z-bias));
  if (car>0) clear = mix(clear,1.0,smoothstep(56.0,73.0,distance(eye.xyz,cars[car].xyz)));
  return clear * beam_skirt(q.xy / q.w) * (car == 0 ? pod_axis.z : 1.0);
}

// The last half-row of the headlamp map holds the two tripod views.
// Each shadow test stays inside its own tile, including the filter.
float flood_light(sampler2DArrayShadow maps, vec3 point, int i) {
  vec4 q = work_lens[i] * vec4(point, 1.0);
  if (q.w < 0.28 || q.w > 23.0) return 0.0;
  vec3 u = q.xyz / q.w;
  float cone = (1.0 - smoothstep(0.11,0.98,dot(u.xy,u.xy))) * (1.0 - smoothstep(15.0,23.0,q.w));
  if (cone < 0.001) return 0.0;
  float side = float(textureSize(maps,0).x);
  vec2 size = vec2(side*0.25, floor(side/6.0));
  vec2 base = side*0.5 + vec2(float(i),2.0)*size;
  vec2 st = (base + clamp((0.5+0.5*u.xy)*size,vec2(1.45),size-1.45))/side;
  #ifdef LOW_COST
  return cone * texture(maps,vec4(st,3.0,0.5+0.5*u.z-0.00051));
  #else
  float clear = 0.0;
  for (int k=0;k<4;k++) {
    vec2 shift = (vec2(k%2,k/2)*2.0-1.0)*0.63/side;
    clear += texture(maps,vec4(st+shift,3.0,0.5+0.5*u.z-0.00023));
  }
  return cone * (clear*0.25);
  #endif
}
vec3 work_colour(int i) {
  return i == 0 ? vec3(1.0,0.726,0.43) : vec3(0.49,0.74,1.0);
}
// Looking toward a low sun, distant receivers can project into the
// innermost map. Crossfade over both view distance and map borders.
float sun_coverage(int ring, vec3 coordinate, float distance_to_eye) {
  vec2 edge = abs(coordinate.xy - 0.5);
  float inset = 1.0 - smoothstep(0.387,0.473,max(edge.x,edge.y));
  float range = 1.0 - smoothstep(1.02,1.73,distance_to_eye / reach[ring]);
  return inset * range * step(0.0, coordinate.z) * step(coordinate.z,1.0);
}

float sunlight(sampler2DArrayShadow maps, vec3 center, float distance_to_eye) {
  for (int ring=0;ring<2;ring++) {
    vec3 pos = (sun_lens[ring] * vec4(center+sun.xyz*0.03,1)).xyz*0.5+0.5;
    if (sun_coverage(ring,pos,distance_to_eye)>0.3) {
      return texture(maps,vec4(pos.xy,float(ring),pos.z));
    }
  }
  return 1.0;
}

// Diffuse view factor of a long strip. Approximate a rectangular
// occluder by combining its two perpendicular strips. A larger gap
// both softens the penumbra and lets more light reach the ground.
float blockage(vec2 offset, vec2 extent, float gap) {
  vec4 edges = extent.xyxy + vec4(offset,-offset);
  vec4 angle = edges * inversesqrt(edges * edges + gap * gap);
  vec2 amount = 0.5 * (angle.xy + angle.zw);
  return amount.x * amount.y;
}

float floor_light(float across, float along, float height, float width, float reach) {
  vec2 edge = abs(vec2(across,along)) - vec2(width,reach);
  float near = 1.0 - smoothstep(0.42,0.84,max(edge.x,edge.y));
  float gap = max(0.065,0.17-height);
  float pan = blockage(vec2(across,along),vec2(width-0.058,reach-0.092),gap);
  return 1.0 - 0.86 * near * pan * (1.0-smoothstep(0.025,0.19,height));
}

// The front beam and shadow camera aim along the normal of the
// cross-member. With a deeper crease on one side, both yaw toward it.
vec2 head_direction(int i) {
  return normalize(vec2(max(0.001,2.0*lamps[i].x), mounts[i].y-mounts[i].x));
}
vec3 beam_axis(int i, vec3 axis, vec3 left) {
  vec2 aim = head_direction(i);
  return axis*aim.x + left*aim.y;
}
vec2 beam_space(int i, float side, float along) {
  vec2 aim = head_direction(i);
  vec2 at = vec2(side,along - 0.5*(mounts[i].x+mounts[i].y));
  return vec2(dot(at,vec2(aim.x,-aim.y)),dot(at,aim.yx));
}
// One headlight can sit further back on a bent panel. The offset
// along the new cross-member follows both displaced lens centres.
float lens_offset(int i) {
  return length(vec2(lamps[i].x, 0.5*(mounts[i].x-mounts[i].y)));
}
float tail_reach(int i) {
  return 0.5*(mounts[i].z+mounts[i].w);
}

// Position of a reversing bulb in car space. A lone lamp sits
// on the right, with a negative signed spacing in the frame.
vec3 clear_source(int i, int j) {
  float side = abs(reversing[i].x);
  return vec3(j == 0 ? side : -side, reversing[i].y, -clear_lens[i][j]);
}
vec3 reverse_colour(float flux) {
  // A dimming tungsten filament loses blue light faster than red.
  return mix(vec3(1.0,0.31,0.078),vec3(1.0,0.66,0.37),sqrt(sqrt(flux)));
}

vec3 spray_light(sampler2DArrayShadow maps, vec3 point) {
  // Light the suspended water from either side. Brake filaments put a
  // faint red pool into the wake immediately behind the rear wheels.
  vec3 light = vec3(0);
  for (int i=0;i<6;i++) {
    vec3 delta = point-cars[i].xyz;
    float d2 = dot(delta,delta);
    if (d2>900.0) continue;
    vec3 axis = heading[i].xyz;
    vec3 up = upright[i].xyz;
    float along = dot(delta,axis);
    float side = dot(delta,cross(up,axis));
    float high = dot(delta,up);
    vec2 beam = beam_space(i,side,along);
    float z = beam.y;
    if (z>0.0) {
      float y = (high-lamps[i].y+z*0.034)/(0.21+z*0.112);
      float reach = lens_offset(i);
      if (abs(y) < 2.5 && abs(beam.x) < reach + 2.5*(0.52+z*0.32)) {
        float clear = beam_clear(maps,point-eye.xyz,i);
        vec2 pair = paired_beams(beam.x,reach,0.52+z*0.32);
        float power = (pair.x + pair.y)*exp(-y*y)*smoothstep(0.0,0.22,z);
        light += vec3(1.0,0.74,0.45)*power*clear*12.0/(13.0+d2);
      }
    } else if (along < -tail_reach(i)+0.48) {
      float back = max(0.0,-along-tail_reach(i));
      light += vec3(1.0,0.039,0.018) * (0.058+0.32*cars[i].w)/(0.37 + back*back + side*side + high*high);
      float flux = reversing[i].w;
      if (flux > 0.0001 && d2 < 64.0) {
        float white = 0.0;
        for (int j=0;j<2;j++) {
          if (j==0 && reversing[i].x<0.0) continue;
          vec3 to = clear_source(i,j)-vec3(side,high,along);
          white += smoothstep(0.0,0.25,to.z)/(0.4+dot(to,to));
        }
        light += reverse_colour(flux) * (0.32*flux*white);
      }
    }
  }
  return light;
}

// One LED strip for the cockpit and both cameras in the car.
vec3 shift_light(float stepAt, float rpm, float limiter) {
  vec3 lamp = mix(vec3(0.23,1.0,0.54),vec3(1.0,0.57,0.03),step(0.55,stepAt));
  if (stepAt > 0.80) lamp = vec3(1.0,0.16,0.02);
  float lit = step(mix(limiter * 0.47, limiter - 450.0, stepAt), rpm);
  if (start_lights > 0.0) {
    lamp = vec3(1.0,0.10,0.04);
    lit = step(stepAt * 4.0 + 0.5, start_lights);
  }
  if (start_lights < 0.0) {
    lamp = vec3(0.23,1.0,0.54);
    lit = 1.0;
  }
  return lamp * (0.18 + 0.82 * lit);
}

// Both the casing and the mud it leaves behind are sampled in tyre
// coordinates. x spans the width in half sections. A positive turn
// advances 68 blocks on the left wheel and 68 in reverse on the right.
vec2 tread_pattern(float x, float blocks, float soft, float blur, float fine) {
  float across = abs(x);
  float pitch = blocks + 0.84 * across - 0.17 * sign(x);
  float block = fract(pitch)-0.5;
  float slit = 0.5-abs(block);
  float cut = 1.0-smoothstep(0.071-soft,0.071+soft,abs(block));
  cut = max(cut, (1.0-smoothstep(0.021-soft,0.021+soft,slit))*fine);
  float groove = min(abs(across-0.296),abs(across-0.684));
  groove = min(groove,across+0.032);
  float channel = 1.0-smoothstep(0.041-blur,0.041+blur,groove);
  return vec2(cut,channel);
}

// The rack sends two independent grip angles and finger releases.
struct Hold { float angle; float feed; };
Hold hand_angle(vec4 grips, float side) {
  if (side < 0.0) return Hold(grips.x,grips.z);
  return Hold(grips.y,grips.w);
}

// Open the grip and draw the wrist back before crossing the rim.
// The return stroke retraces this path in reverse. Both driver models
// use the same release, even on a downshift with no intervening grip.
struct Reach { float across; float forward; float spread; float lift; };
Reach reach_for(float t, bool columnShift) {
  // A column shift ends farther into the dash. Cross the wheel early
  // so an open hand can slide over the handle before the grip closes.
  float across = smoothstep(columnShift ? 0.32 : 0.24,columnShift ? 0.742 : 0.82,t);
  float forward = columnShift ? smoothstep(0.61,0.87,t) : smoothstep(0.57,0.83,t);
  float spread = smoothstep(0.0,0.175,t)*(1.0-smoothstep(columnShift ? 0.83 : 0.85,1.0,t));
  float lower = columnShift ? smoothstep(0.62,0.87,t) : smoothstep(0.59,0.83,t);
  float lift = smoothstep(0.13,0.41,t)*(1.0-lower);
  // The column joint sits just outside the rim in third and fourth.
  // Lift before extending the little finger past the pivot.
  float away = columnShift ? 35.0*(1.0-smoothstep(0.18,0.35,t)) : 2.8;
  return Reach(across, forward, spread, 113.0*lift+(4.0+away)*spread*spread);
}

// First and third are down on the 601. The outer pair draws the
// selector out of the dash. Cross the gate with the grip in neutral.
// R sits beyond first on the column. The T50 uses the rear slot
// across from fifth. Our other floor boxes use a left-hand lockout.
vec2 gate(float g, bool columnShift, float seat) {
  if (g < 0.5) {
    if (columnShift) return vec2(96.0,0.09);
    return seat > 0.0 ? vec2(39.0,-38.0) : vec2(-64.0,42.0);
  }
  if (columnShift) return vec2((g > 2.5 ? 41.0 : 72.0), mod(g,2.0) > 0.5 ? 0.09 : 1.33);
  return vec2((floor((g-1.0)*0.5)-1.0)*39.0,mod(g,2.0) > 0.5 ? 42.0 : -38.0);
}
vec2 travel(vec3 gears, bool columnShift, float seat) {
  vec2 a = gate(gears.x,columnShift,seat), b = gate(gears.y,columnShift,seat);
  // rack.operate advances only after the hand closes on the selector.
  // An in-line shift crosses neutral in one stroke. For a lane
  // change, round off the two corners as the grip passes neutral.
  float t = gears.z;
  if (a.x == b.x) return mix(a,b,smoothstep(0.0,1.0,t));
  float middle = columnShift ? 0.71 : 0.0;
  float y = mix(a.y, middle, smoothstep(0.0,0.56,t));
  return vec2(mix(a.x,b.x,smoothstep(0.22,0.78,t)),mix(y,b.y,smoothstep(0.44,1.0,t)));
}

// Plate illumination occupies the upper range of the material buffer.
// Keep the low end precise enough to resolve the diffuse penumbra.
vec3 plate_light(float stuff) {
  return vec3(1.0,0.735,0.434) * ((stuff-8.0)*0.25);
}
