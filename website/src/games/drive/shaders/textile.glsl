uniform sampler2DArray materials;

// Four scanned heights with wrapped borders. Use the continuous
// gradients so the seam never forces a coarse mip level.
float textile(vec2 st, vec2 tile) {
  const float span = 480.0 / 1024.0;
  vec2 uv = tile*0.5 + 16.0/1024.0 + fract(st)*span;
  return textureGrad(materials,vec3(uv,14.0),dFdx(st)*span,dFdy(st)*span).r - 0.5;
}

// Height in millimetres. Project the surface gradient back on to the
// cloth so the nap moves with the skinned mesh and folds naturally.
vec3 nap(vec3 position, vec3 n, float relief) {
  vec3 dx = dFdx(position), dy = dFdy(position);
  vec3 u = cross(dy,n), v = cross(n,dx);
  float unit = dot(dx,u);
  vec3 slope = u*dFdx(relief)+v*dFdy(relief);
  return normalize(n-sign(unit)*slope / max(0.06,abs(unit)));
}

// Passenger and driver views use the same material numbers, UV layout
// and stitching. Return relief in millimetres for the two view spaces.
float tailoring(uint kind, uint piece, vec2 skin, float grit, inout vec3 base) {
  if (kind >= 8u && kind <= 10u) {
    // Hands, cuff and sleeves share continuous coordinates along the seams.
    vec2 uv = skin;
    float u = abs(uv.x - 0.50);
    float t = uv.y;
    vec3 ivory = vec3(0.69,0.61,0.49);
    vec3 red = vec3(0.53,0.046,0.016);
    vec2 scale = kind==9u ? vec2(0.91,1.37) : kind==8u ? vec2(0.90,0.71) : vec2(0.56,0.76);
    vec2 tile = kind==9u ? vec2(0,1) : kind==8u ? vec2(1,0) : vec2(1,1);
    float weave = textile(uv*scale,tile);
    vec2 pixel = fwidth(uv);
    float detail = 1.0-smoothstep(0.012,0.065,max(pixel.x,pixel.y));
    float relief = kind==9u ? 0.89 : kind==8u ? 0.49 : 0.23;
    float seam;
    if (kind == 8u) {
      seam = abs(u-0.18 + 0.04*sin(8.0*t));
      base = mix(base, red, smoothstep(0.15,0.19,u+0.04*sin(8.0*t)));
      // Perforated leather with a reinforced knuckle panel. Fade the
      // punch pattern to its mean coverage once the holes are subpixel.
      vec2 holes = uv * vec2(38.0,20.0);
      vec2 footprint = fwidth(holes);
      float diameter = clamp(0.5*max(footprint.x,footprint.y),0.0001,0.52);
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
      // Roll the stripe from the cuff onto the outside of the elbow.
      // The broad shoulder panel ends beneath a separate top seam.
      float panel = 0.5+0.203*smoothstep(0.17,0.93,t)-0.07*smoothstep(1.37,2.24,t);
      float side = abs(uv.x-panel);
      float width = 0.041+0.018*smoothstep(1.17,2.03,t);
      float edge = side-width;
      float show = 1.0-smoothstep(2.07,2.27,t);
      float aa = clamp(fwidth(edge)*0.43,0.0007,0.011);
      float band = 1.0-smoothstep(-aa,aa,edge);
      float welt = 1.0-smoothstep(0.005-aa,0.005+aa,abs(edge-0.006));
      seam = min(abs(edge-0.016),abs(t-0.24));
      seam = min(seam,abs(t-2.212));
      if (abs(t-0.195)<0.035) base = red;
      if (abs(t-0.149)<0.01) base = ivory;
      base = mix(base,red*0.88,band*show);
      base = mix(base,ivory,welt*show);
      weave += 0.34*welt*show;
      if (t<0.10) {
        base = red * (0.32+0.38*smoothstep(0.025,0.096,t));
        if (abs(t-0.075)<0.005 && fract(uv.x*47.0)<0.56) base += ivory*0.15;
        if (abs(t-0.094)<0.008) base = vec3(0.018);
      }
      base *= 0.42 + 0.58*smoothstep(0.025,0.16,t);
    } else {
      seam = abs(u-0.26);
      // Let the index finger's ivory patch wrap over the first joint.
      if (piece == 0u) {
        float hem = t - 0.46 + 0.034*cos(uv.x*2.0*PI);
        vec3 panel = mix(red,ivory,smoothstep(0.16,0.21,t));
        base = mix(panel,base,smoothstep(-0.02,0.02,hem));
        seam = min(seam,abs(hem-0.017));
      }
      if (piece > 0u) {
        float edge = t - 0.35 + 0.095*cos(uv.x*2.0*PI);
        base = mix(red*0.68,base,smoothstep(-0.02,0.02,edge));
        if (abs(edge)<0.013) base = ivory*0.7;
        float bend = t - 0.676 + 0.058*sin(uv.x*2.0*PI);
        float crease = 1.0-smoothstep(0.0,0.039,abs(bend));
        float folds = 1.0-smoothstep(0.0,0.027,abs(abs(bend)-0.055));
        float worn = smoothstep(0.82,0.90,t) * (1.0-smoothstep(0.09,0.34,u));
        base *= (1.0 - 0.27*crease - 0.21*folds - 0.34*worn) * (1.0+grit*0.37);
        weave += 0.37*worn - 0.81*crease - 0.41*folds;
        seam = min(seam,abs(edge-0.01));
      }
      base *= 0.45 + 0.47 * (1.0-smoothstep(0.12,0.34,u));
    }
    float ridge = mix(0.04,1.0-smoothstep(0.0,0.014,seam),detail);
    base *= (1.0-0.55*ridge) * (1.0 + weave*0.69);
    float thread = 1.0-smoothstep(0.001,0.005,abs(seam-0.013));
    thread *= detail*smoothstep(0.24,0.36,abs(fract(t*27.0)-0.5));
    base += 0.19*ivory*thread;
    return weave*relief - ridge*0.46 + thread*0.34;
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
    float stepSize = fwidth(needle);
    float thread = groove*mix(smoothstep(0.09,0.24,abs(fract(needle)-0.5)),
                              0.67,smoothstep(0.18,0.63,stepSize));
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
    return 0.38*lip - 0.40*groove + 0.34*thread + 0.64*weave + 0.34*crest;
  }

  return 0.0;
}

float line(float x, float at_x, float half_wide) {
  float soft = max(fwidth(x), 1.0e-4);
  return 1.0 - smoothstep(half_wide - soft * 0.5, half_wide + soft, abs(x - at_x));
}

// The same pleats and stitching seen through the side windows and
// from the driving seat. Positions on the door are in body metres.
vec3 door_card(vec3 tint, vec3 local, bool pleated, bool golf) {
  vec3 red = vec3(0.53,0.046,0.016);
  // The GTI has thin red threads over a tartan insert. The 601
  // and Escort use closely spaced pleats in the vinyl instead.
  float rib = pleated ? 0.036 : 0.062;
  vec2 cell = local.zy / rib;
  vec2 fade = 1.0-smoothstep(vec2(0.20),vec2(0.71),fwidth(cell));
  vec2 pitch = fract(cell)-0.5;
  float groove = line(pitch.x,0.0,0.025)*fade.x;
  tint *= 1.0-0.44*groove+0.12*line(pitch.x,0.055,0.028)*fade.x;
  if (golf) {
    float check = line(pitch.y,0.0,0.14)*fade.y+line(pitch.x,0.0,0.14)*fade.x;
    float stripe = max(line(pitch.y,0.35,0.023)*fade.y,line(pitch.x,0.35,0.023)*fade.x);
    tint = mix(tint*(1.0+0.62*check),red*0.49,stripe);
  }
  return tint;
}

vec3 leg_trim(vec3 tint, vec2 skin, uint kind) {
  float seam = abs(skin.x-0.5);
  vec3 ivory = vec3(0.69,0.61,0.49);
  vec3 red = vec3(0.53,0.046,0.016);
  if (kind == 35u) {
    // The seam curves over the knee and ends just before the cuff.
    float centre = 0.688-0.017*smoothstep(8.0,13.0,skin.y);
    float stripe = abs(skin.x-centre);
    float leg = 1.0-smoothstep(24.1,24.3,skin.y);
    tint = mix(tint,red*0.79,line(stripe,0.0,0.027)*leg);
    tint = mix(tint,ivory,line(stripe,0.031,0.0045)*leg);
    float border = line(skin.y,24.23,0.07);
    float knee = line(abs(skin.y-11.9),3.7,0.07)*line(seam,0.0,0.21);
    tint *= 1.0-0.49*max(border,knee);
  } else if (skin.y > 0.0) {
    // Raised toe cap, piping and the small contrasting speed stripe.
    float toe = smoothstep(11.9,12.12,skin.y);
    float rim = line(seam,0.158,0.010);
    tint *= 1.0-0.18*toe-0.33*line(skin.y,12.2,0.066);
    tint = mix(tint,ivory*0.80,rim);
    float field = line(seam,0.240,0.062);
    float dash = line(skin.y+16.0*seam,11.9,0.38);
    tint = mix(tint,ivory*0.84,field*dash);
  }
  return tint;
}
