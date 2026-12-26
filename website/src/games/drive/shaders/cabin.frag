in vec3 position;
in vec3 sunshine;
uniform vec2 viewport;
uniform highp sampler2D cabin_depth;
in vec3 facing;
in vec3 local;
in vec3 colour;
in vec2 skin;
flat in uvec4 made;
uniform mat3 basis;
uniform vec2 cluster;
uniform int chassis;
uniform vec4 driver;
uniform sampler2D instruments;
uniform sampler2D grain;
uniform sampler2DArray materials;
uniform samplerCube mirror;
uniform sampler2D rearview;
uniform sampler2D metered;
uniform sampler2DArrayShadow shadows;
layout(location = 0) out vec4 result;

vec3 world(vec3 v) { return basis * vec3(v.xy, -v.z); }

// A finger, the rim and the stitching are only a few millimetres
// apart. Measure separation in the driver's frame, not in pixels.
float proximity(vec3 n) {
  float scale = min(viewport.y / 720.0, viewport.x / 1050.0);
  vec2 stepBy = vec2(668.0 * scale) / viewport;
  vec2 start = gl_FragCoord.xy / viewport;
  float tile = float(textureSize(cabin_depth,0).y);
  vec2 grid = vec2(2.0,1.0)*tile;
  vec2 dir = vec2(0.82,0.57236);
  float hits = 0.0;
  #ifdef LOW_COST
  const int count = 8;
  #else
  const int count = 16;
  #endif
  for (int i = 0; i < count; ++i) {
    float t = (float(i)+0.5)/float(count);
    float r = 2.2 + t*t*42.0;
    vec2 sampleAt = floor(grid*(start + dir*stepBy*(r/position.z)));
    dir = mat2(-0.73737,0.67549,-0.67549,-0.73737)*dir;
    if (any(lessThan(sampleAt,vec2(0.0))) || any(greaterThanEqual(sampleAt,grid))) continue;
    float d = texelFetch(cabin_depth,ivec2(sampleAt),0).r;
    if (d>=1.0) continue;
    float z = 200.0/(1.0-d);
    vec2 shift = ((sampleAt+0.5)/grid - start)/stepBy;
    vec3 other = vec3(position.xy/position.z + shift,1.0)*z;
    vec3 v = other-position;
    float gap = max(0.0,dot(n,v)-0.58);
    hits += max(0.0,gap*inversesqrt(1.0+dot(v,v))-0.09)
       * (1.0-smoothstep(120.0,4400.0,dot(v,v)));
  }
  return max(0.14,1.0-2.65*hits/float(count));
}

// Small taps let the glove cast a soft edge over the suede and hide
// quantisation as the steering wheel crosses the light.
float through_cabin(float nl) {
  if (any(greaterThan(abs(sunshine.xy-0.5),vec2(0.49)))) return 1.0;
  float tile = float(textureSize(cabin_depth,0).y);
  vec2 center = (sunshine.xy+vec2(2.0,0.0))*tile - 0.5;
  float bias = (0.50 + 0.72*(1.0-nl))/tile;
  float sum = 0.0;
  for (int i=-1; i<=2; ++i) {
    for (int j=-1; j<=2; ++j) {
      vec2 w = 1.0 - 0.5*abs(fract(center)-vec2(i,j));
      float d = texelFetch(cabin_depth,ivec2(center)+ivec2(i,j),0).r;
      sum += w.x*w.y * smoothstep(sunshine.z-2.0*bias,sunshine.z-bias,d);
    }
  }
  return 0.25*sum;
}

// Four scanned heights with wrapped borders. Use the continuous
// gradients so the seam never forces a coarse mip level.
float textile(vec2 st, vec2 tile) {
  const float span = 480.0 / 1024.0;
  vec2 uv = tile*0.5 + 16.0/1024.0 + fract(st)*span;
  return textureGrad(materials,vec3(uv,14.0),dFdx(st)*span,dFdy(st)*span).r - 0.5;
}

// Height in millimetres. Project the surface gradient back on to the
// cloth so the nap moves with the skinned mesh and folds naturally.
vec3 nap(vec3 n, float relief) {
  vec3 dx = dFdx(position), dy = dFdy(position);
  vec3 u = cross(dy,n), v = cross(n,dx);
  float unit = dot(dx,u);
  vec3 slope = u*dFdx(relief)+v*dFdy(relief);
  return normalize(n-sign(unit)*slope / max(0.06,abs(unit)));
}

// The centre and outside mirrors sample different angular ranges of
// the same exposure. A little light from hot bulbs spreads in the glass.
vec3 silver(vec2 ray, float exposure) {
  vec2 st = ray / vec2(2.30,0.46) + 0.5;
  vec3 c = textureLod(rearview,st,0.0).rgb;
  // Diffusion in the glass and the driver's eye. Average radiance
  // before tone mapping so the halo dims as a lamp recedes.
  float lod = log2(float(textureSize(rearview,0).y)/96.0);
  vec3 near = textureLod(rearview,st,1.8+lod).rgb;
  vec3 far = textureLod(rearview,st,3.8+lod).rgb;
  c = 0.93*c + 0.07*near;
  c += max(near-vec3(0.9),vec3(0.0))*0.14 + max(far-vec3(0.21),vec3(0.0))*0.16;
  return pow(film(c * exposure),vec3(0.455))*vec3(0.86,0.96,1.0);
}

// Rotate the reflected ray into the lightly downward-facing camera.
// The same glass still works when the driver leans towards the door.
vec3 in_mirror(vec3 d, bool centre) {
  vec2 ray = vec2(d.x*1.0009675,d.y-0.044*d.z)/max(0.001,-d.z-0.044*d.y);
  float meter = clamp(exp2((-0.55 - texelFetch(metered,ivec2(0),0).r)*0.62),0.5,3.0);
  vec3 c = silver(ray, mood.w*mix(1.34,meter,0.64));
  if (centre) {
    float brace = abs(abs(ray.x) - (0.50-0.40*ray.y));
    float edge = 1.0-smoothstep(0.008,0.016,brace);
    float seal = 1.0-smoothstep(0.0,0.012,0.16-abs(ray.y));
    c = mix(c,vec3(0.030,0.036,0.042),max(edge,seal)*0.95);
    float heat = abs(fract((ray.y-0.017*ray.x)*22.0)-0.5);
    c *= 1.0-0.086*(1.0-smoothstep(0.01,0.10,heat));
    c += vec3(0.014,0.017,0.021)*smoothstep(-0.15,0.18,ray.y);
  } else {
    c += vec3(0.018,0.026,0.035);
  }
  vec2 off = smoothstep(vec2(1.07,0.203),vec2(1.15,0.23),abs(ray));
  return mix(c,vec3(0.061,0.078,0.087),max(off.x,off.y));
}

void main() {
  vec3 n = normalize(facing);
  vec3 v = normalize(-position);
  vec3 base = colour;
  float rough = float(made.x) / 255.0;
  float metal = float(made.y) / 255.0;
  uint kind = made.z;
  if (kind == 14u || kind == 15u) {
    vec3 ray = reflect(-v,n);
    vec3 glass = in_mirror(ray,kind==15u);
    if (kind == 14u) {
      // A bead on the wing glass bends a small patch of the real
      // rear view. The mirror under the headlining remains dry.
      vec2 pane = skin*vec2(0.164,0.094)+vec2(0.232,0.751);
      vec4 water = wet_pane(pane,max(0.00012,0.43*length(fwidth(pane))));
      if (water.z>0.015) {
        vec3 carried = normalize(ray+vec3(clamp(water.xy,vec2(-1),vec2(1))*vec2(-0.15,0.14),0));
        vec3 lens = in_mirror(carried,false);
        lens += vec3(0.23,0.27,0.31)*smoothstep(0.12,0.89,-water.y);
        glass = mix(glass,lens,water.z);
      }
    }
    result = vec4(glass,1.0);
    return;
  }
  vec2 st = local.xy + local.z * vec2(0.43,0.89);
  vec3 grit = texture(grain, st / 148.0).rgb - 0.5;
  float shade = proximity(n);
  float occlusion = 0.9;
  if (kind == 1u || kind == 3u) {
    // Mottled suede and the nap of the steering wrap.
    vec2 fabric = kind == 3u ? skin * vec2(0.81,0.13) : st/310.0;
    float height = textile(fabric,vec2(0,0));
    base *= 1.0 + height * 0.57 + grit.b * 0.24;
    n = nap(n, height*0.27);
    if (kind == 1u) {
      // Burgundy upper trim on the early GT Apex.
      if (chassis == 0) base *= vec3(1.43,0.64,0.61);
      if (chassis == 5) base *= vec3(1.38,1.31,1.07);
      // Stitched seam along the leading edge of the dash.
      float edge = skin.y - 10.0;
      base *= 0.39 + 0.61 * smoothstep(0.0,0.52,abs(edge));
      float stitch = abs(fract((local.x + edge) / 5.4) - 0.5);
      if (abs(abs(edge)-0.58) < 0.11 && stitch < 0.31) base = vec3(0.14,0.12,0.105);
    }
    if (kind == 3u) {
      float seam = abs(skin.y - 3.78);
      float stitch = abs(fract(skin.x * 26.0 + 1.2 * seam) - 0.5);
      base *= smoothstep(0.0,0.12,seam);
      if (seam < 0.13 && stitch < 0.11) base = vec3(0.54,0.30,0.13);
    }
  } else if (kind == 2u) {
    // Twill weave under clear resin.
    vec2 weave = vec2(st.x + st.y, st.x - st.y) * 0.19;
    float fibre = mix(weave.x, weave.y, step(2.0,mod(floor(weave.x)+floor(weave.y),4.0)));
    base *= 0.60 + 0.35 * cos(fibre * PI * 2.0);
    rough += grit.b * 0.12;
  } else {
    n = normalize(n + grit * 0.06);
  }

  if (kind >= 8u && kind <= 10u) {
    // Hands, cuff and sleeves share continuous coordinates along the seams.
    vec2 uv = skin;
    float u = abs(uv.x - 0.50);
    float t = uv.y;
    vec3 ivory = vec3(0.69,0.61,0.49);
    vec3 red = vec3(0.53,0.046,0.016);
    float leather = textile(uv * vec2(0.90,0.71),vec2(1,0));
    float cloth = textile(uv * vec2(0.91,1.37),vec2(0,1));
    float buck = textile(uv * vec2(0.56,0.76),vec2(1,1));
    float weave = kind==9u ? cloth : kind==8u ? leather : buck;
    float relief = kind==9u ? 0.89 : kind==8u ? 0.49 : 0.23;
    float seam;
    if (kind == 8u) {
      seam = abs(u-0.18 + 0.04*sin(8.0*t));
      base = mix(base, red, smoothstep(0.15,0.19,u+0.04*sin(8.0*t)));
      // Perforated leather with a reinforced knuckle panel. Fade the
      // punch pattern to its mean coverage once the holes are subpixel.
      vec2 holes = uv * vec2(38.0,20.0);
      vec2 footprint = fwidth(holes);
      float diameter = min(0.52,0.5*max(footprint.x,footprint.y));
      float dist = length(fract(holes) - 0.5);
      float punch = 1.0-smoothstep(0.18-diameter,0.18+diameter,dist);
      punch = mix(punch,0.102,smoothstep(0.16,0.48,diameter));
      vec2 panelUV = vec2((uv.x-0.5)*1.25,t-0.58);
      panelUV.y += panelUV.x*0.32;
      vec2 q = abs(panelUV)-vec2(0.101,0.106);
      float border = length(max(q,0.0))+min(0.0,max(q.x,q.y))-0.052;
      float guard = 1.0-smoothstep(-0.005,0.004,border);
      seam = min(seam,abs(border));
      base = mix(base*(1.0-0.62*punch),vec3(0.018,0.016,0.019),guard);
      float mark = abs(uv.x - 0.48 - 0.31*(t-0.57));
      float trim = (1.0-smoothstep(0.075,0.080,mark)) * smoothstep(0.009,0.014,abs(mark-0.028));
      trim *= (1.0-smoothstep(0.096,0.102,abs(t-0.56))) * guard;
      base = mix(base,mark<0.028 ? red : ivory,trim);
      weave += 0.38*guard - 0.29*punch*(1.0-guard);
      base *= 0.79+0.21*smoothstep(0.8,0.9,t);
    } else if (kind == 9u) {
      seam = min(abs(u-0.24),abs(t-0.24));
      if (u<0.067 || abs(t-0.195)<0.035) base = red;
      if (abs(t-0.149)<0.01 || abs(u-0.073)<0.009) base = ivory;
      if (t<0.10) {
        base = red * (0.32+0.38*smoothstep(0.025,0.096,t));
        if (abs(t-0.075)<0.005 && fract(uv.x*47.0)<0.56) base += ivory*0.15;
        if (abs(t-0.094)<0.008) base = vec3(0.018);
      }
      base *= 0.42 + 0.58*smoothstep(0.025,0.16,t);
    } else {
      seam = abs(u-0.26);
      if (made.w == 0u && t<0.45) base = mix(red,ivory,smoothstep(0.16,0.21,t));
      if (made.w > 0u) {
        float edge = t - 0.35 + 0.095*cos(uv.x*2.0*PI);
        base = mix(red*0.68,base,smoothstep(-0.02,0.02,edge));
        if (abs(edge)<0.013) base = ivory*0.7;
        float bend = t - 0.676 + 0.058*sin(uv.x*2.0*PI);
        float crease = 1.0-smoothstep(0.0,0.039,abs(bend));
        float folds = 1.0-smoothstep(0.0,0.027,abs(abs(bend)-0.055));
        float worn = smoothstep(0.82,0.90,t) * (1.0-smoothstep(0.09,0.34,u));
        base *= (1.0 - 0.27*crease - 0.21*folds - 0.34*worn) * (1.0+grit.r*0.37);
        weave += 0.37*worn - 0.81*crease - 0.41*folds;
        seam = min(seam,abs(edge-0.01));
      }
      base *= 0.45 + 0.47 * (1.0-smoothstep(0.12,0.34,u));
    }
    float ridge = 1.0-smoothstep(0.0,0.014,seam);
    base *= (1.0-0.55*ridge) * (1.0 + weave*0.69);
    float thread = 1.0-smoothstep(0.001,0.005,abs(seam-0.013));
    thread *= smoothstep(0.24,0.36,abs(fract(t*27.0)-0.5));
    base += 0.19*ivory*thread;
    n = nap(n, weave*relief - ridge*0.46 + thread*0.34);
  }

  if (kind == 12u || kind == 13u) {
    // Woven cuff, rolled piping and embroidered fastening tab.
    bool tab = kind == 13u;
    vec2 ends = min(skin,1.0-skin);
    float edge = tab ? min(ends.x*2.15,ends.y) : ends.y;
    float weave = textile(skin * (tab ? vec2(0.31,0.15) : vec2(1.25,0.21)),vec2(0,1));
    float lip = 1.0-smoothstep(0.028,0.077,abs(edge-0.12));
    float groove = 1.0-smoothstep(0.0,0.072,abs(edge-0.22));
    float needle = ends.x*2.15 < ends.y && tab ? skin.y*10.0 : skin.x*(tab ? 25.0 : 89.0);
    float thread = groove*smoothstep(0.09,0.24,abs(fract(needle)-0.5));
    vec3 ivory = vec3(0.69,0.61,0.49);
    float crest = 0.0;
    if (tab) {
      // Four glyphs on the same atlas as the steering pad.
      const int letters[4] = int[](65,80,69,88);
      vec2 at = vec2((skin.x-0.251-0.052*(skin.y-0.5))/0.148,1.0-(skin.y-0.082)/0.836);
      float cell = float(letters[int(clamp(floor(at.x),0.0,3.0))] - 32);
      vec2 grid = vec2(mod(cell,8.0), floor(cell/8.0));
      vec2 uv = vec2(0.5+(fract(at.x)-0.5)*0.63,clamp(at.y,0.0,1.0));
      float d = textureLod(materials,vec3((grid+uv)/8.0,13.0),0.0).r;
      float blur = clamp(fwidth(d)*0.54,0.06,0.27);
      if (at.x>=0.0 && at.x<4.0) crest = smoothstep(0.5-blur,0.5+blur,d);
      float bar = abs(skin.x-0.184+0.086*(0.5-skin.y));
      float accent = (1.0-smoothstep(0.016,0.029,bar))*smoothstep(0.24,0.28,ends.y);
      base = mix(base,vec3(0.63,0.045,0.012),accent);
      base = mix(base,ivory,crest);
      base += vec3(0.018)*lip;
      crest += accent;
    } else {
      base = mix(base,ivory*0.76,lip);
    }
    base *= (1.0 + weave*0.78 - 0.47*groove);
    base += ivory*thread*(tab ? 0.15 : 0.31);
    n = nap(n,0.38*lip - 0.40*groove + 0.34*thread + 0.64*weave + 0.34*crest);
  }

  if (kind == 7u) {
    // Moulded lettering on the steering pad uses the same signed
    // distance field as the dials. Leave the leather visible around it.
    float glyph = textureLod(materials,vec3(skin,13.0),0.0).r;
    float blur = clamp(fwidth(glyph)*0.54,0.06,0.30);
    if (glyph < 0.5-blur) discard;
    base *= smoothstep(0.5-blur,0.5+blur,glyph);
  }
  if (kind == 0u && made.w == 255u) {
    vec2 leather = st/62.0;
    float relief = textile(leather,vec2(0,0));
    n = nap(n,relief*0.14);
    base *= 1.0+relief*0.40+grit.r*0.18;
  }
  vec3 normal = world(n);
  vec3 reflected = reflect(-world(v), normal);
  float nv = clamp(dot(n, v), 0.0, 1.0);
  float exposure = mood.w * clamp(exp2((-0.55 - texelFetch(metered, ivec2(0), 0).r) * 0.62), 0.5, 3.0);
  vec3 env = textureLod(mirror, reflected, rough * 6.0).rgb;
  float fresnel = 0.04 + 0.96 * pow(1.0 - nv, 5.0);
  if (kind == 4u || kind == 5u) {
    vec2 uv = vec2((skin.x + float(kind - 4u)) * 0.5, skin.y);
    vec3 lcd = texture(instruments, uv).rgb;
    float bezel = min(min(skin.x,1.0-skin.x)*2.0,min(skin.y,1.0-skin.y));
    bool clock = kind == 4u && made.w == 255u;
    float brightness = 0.91 + 0.035 * sin(skin.y * 690.0);
    vec3 glass = env * fresnel * exposure * 0.76 + vec3(0.004,0.007,0.010);
    glass += vec3(0.024,0.029,0.036) * smoothstep(0.60, 1.35, skin.y + skin.x * 0.32);
    if (kind == 4u && chassis == 5 && !clock) {
      // The 601 clocks are mounted on a painted steel plate. Preserve
      // the markings but lose the LCD scan lines on its stippled finish.
      float chip = texture(grain, st / 38.0).g;
      float falloff = smoothstep(0.0,0.12,bezel);
      brightness = (0.66 + 0.18*chip) * (0.84+0.16*falloff);
      glass *= 0.39;
      glass += 0.043 * env * exposure * (0.55 + chip);
    }
    if (kind == 4u && chassis == 0) {
      // The GT Apex uses a single smoked window over the phosphors.
      // Let the bright bars scatter a little onto their unlit neighbours.
      vec2 dx = vec2(2.3/float(textureSize(instruments,0).x),0.0);
      vec2 dy = vec2(0.0,2.3/float(textureSize(instruments,0).y));
      vec3 spread = texture(instruments,uv+dx).rgb + texture(instruments,uv-dx).rgb
                  + texture(instruments,uv+dy).rgb + texture(instruments,uv-dy).rgb;
      glass = glass*0.52 + spread*spread*vec3(0.004,0.008,0.009);
      brightness = 0.96 - 0.14*smoothstep(0.8,1.0,skin.y);
    }
    if (clock) {
      // The top of the bezel shades the dial. Light from the bulbs
      // spreads into the printed face beneath the curved glass.
      vec2 p = local.xy;
      float r = length(p);
      vec2 texel = 1.7/vec2(textureSize(instruments,0));
      vec3 scatter = texture(instruments,uv+texel).rgb + texture(instruments,uv-texel).rgb
                   + texture(instruments,uv+texel*vec2(-1,1)).rgb + texture(instruments,uv-texel*vec2(-1,1)).rgb;
      glass = glass * 0.67 + 0.016*scatter*scatter;
      glass += 0.030 * smoothstep(0.50,0.93,p.y + 0.25*p.x)*vec3(0.64,0.75,0.89);
      glass += vec3(0.057,0.023,0.005)*smoothstep(0.83,0.98,r);
      brightness = (1.0-0.44*smoothstep(0.86,1.04,r)) * (0.95-0.085*p.y);
    }
    result = vec4(sqrt(glass * shade + lcd * lcd * brightness * smoothstep(0.0,0.05,bezel)),1.0);
    return;
  }
  if (kind == 6u) {
    float stepAt = float(made.w) / 255.0;
    result = vec4(shift_light(stepAt,driver.z,cluster.y),1.0);
    return;
  }
  vec3 light = sun.xyz;
  float nl = max(dot(normal, light),0.0);
  vec3 h = normalize(world(v) + light);
  float nh = max(dot(normal,h),0.0);
  float a = rough * rough;
  float d = a*a / (PI * pow(nh*nh*(a*a-1.0)+1.0,2.0));
  vec3 f = mix(vec3(fresnel), base, metal);
  // Sample the world shadow just beyond the windscreen, outside our own roof.
  vec3 q = (sun_lens[0] * vec4(world(position)*0.001 + light * 1.4,1.0)).xyz * 0.5 + 0.5;
  float sunlit = texture(shadows,vec4(q.xy,0.0,q.z-0.00015));
  // The sun must enter through glass, then clear the A-pillar,
  // rim and hands. The roof itself is above the screen.
  vec3 toward = transpose(basis) * light * vec3(1.0,1.0,-1.0);
  float high = (353.0-position.y) / max(0.001,toward.y);
  vec3 roof = position + high*toward;
  float opening = max(abs(roof.x+195.0*cluster.x)-639.0, max(roof.z-575.0,-665.0-roof.z));
  sunlit *= smoothstep(-24.0,35.0,opening);
  if (sunlit * nl > 0.0) sunlit *= through_cabin(nl);
  float skylight = smoothstep(-0.2,0.44,n.y);
  float open = smoothstep(-365.0,-160.0,position.y);
  occlusion *= 0.28 + 0.72 * open;
  // Contact shade below the hood and around the two display mounts.
  float panel = min(length((local.xy-vec2(88,-225))/vec2(151,88)),
                    length((local.xy-vec2(-358,-236))/vec2(165,105)));
  if (local.z > 700.0) occlusion *= mix(0.24,1.0,smoothstep(0.97,1.37,panel));
  vec3 diffuse = base * (1.0-metal);
  vec3 c = from_above(normal) * diffuse * occlusion;
  c += env * f * mix(0.09,0.65,skylight) * occlusion;
  c += SUN * sunlit * nl * (diffuse / PI + f * d * 0.4) * (0.25 + 0.75 * open);
  // Light through the side windows, plus the soft sheen of cloth fibres.
  c += (0.25 + 0.37 * abs(n.x)) * base;
  if (kind == 1u || kind == 3u) {
    c += base * (0.72 + 0.36 * grit.x) * pow(1.0 - nv, 2.0);
    c += vec3(0.072,0.059,0.046) * open * smoothstep(0.12,0.83,n.y);
  }
  if ((kind >= 8u && kind <= 10u) || kind == 12u || kind == 13u) {
    c += base * (0.22+0.3*grit.b) * (1.0 - nv);
    c *= 0.72 + 0.28 * smoothstep(0.0,0.85,n.y);
  }
  c += base * 0.23 * (1.0 - nv);
  c *= shade;
  vec3 srgb = pow(film(c * exposure * 1.42), vec3(0.455));
  float dust = hash12(floor(st * 1.5)) - 0.5;
  result = vec4(srgb + dust * 0.027 + vec3(0.014,0.016,0.022),1.0);
}
