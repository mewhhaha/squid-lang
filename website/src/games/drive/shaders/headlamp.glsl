#if defined(CAR) && !defined(SHADOW)
// A lens can shrink from hundreds of pixels across to a handful
// in a drive-by. Use the angular average of the resolved parabola
// before individual prisms alias. The bowl and the moving hot spot
// each have mean weight 1 across the clear aperture.
vec3 lamp_mean(vec2 q, vec3 view, float height, bool round_glass, bool yellow, float pixel) {
  // Two fitted lobes for the central beam and its wider fan, plus
  // the light passing directly through the cover. The round reflector
  // is a little deeper. Its falloff differs in both directions.
  vec2 aim = view.xy + vec2(0.0,0.036);
  vec2 broad = (view.xy+vec2(0.0,round_glass ? 0.027 : 0.038))
             * (round_glass ? vec2(3.94,5.02) : vec2(3.98,5.89));
  vec2 tight = (view.xy+vec2(0.0,0.034))
             * (round_glass ? vec2(5.00,12.56) : vec2(4.50,14.06));
  vec2 cover = round_glass ? (view.xy+vec2(0.0,0.105))*vec2(0.765,0.714)
                           : (view.xy-vec2(0.0,0.064))*vec2(0.714,1.175);
  vec3 powers = exp(-vec3(dot(cover,cover),dot(broad,broad),dot(tight,tight)));
  float average = round_glass
    ? 0.119+0.197*view.z+0.017*view.y+dot(powers,vec3(0.592,0.984,1.127))
    : 0.26+0.181*view.z-0.058*view.y+dot(powers,vec3(0.389,1.305,0.723));
  vec2 spot = aim*vec2(0.68,0.62/height);
  spot *= inversesqrt(max(1.0,dot(spot,spot)*5.92));
  vec2 off = q-spot;
  float bulb = max(0.0,1.0-3.0*dot(off,off));
  float core = bulb*bulb*(round_glass ? 9.0 : 11.45916);
  float radius2 = round_glass ? dot(q,q) : max(q.x*q.x,q.y*q.y);
  float shell = max(0.0,1.0-radius2);
  float cell = 3.0*shell*shell;
  float visible = 1.0-smoothstep(0.065,0.32,pixel);
  float shape = mix(1.0,mix(cell,core,0.44),0.76*visible);
  vec3 warm = mix(vec3(1.0,0.664,0.35),vec3(1.0,0.805,0.52),smoothstep(0.56,2.4,average));
  if (yellow) warm = vec3(1.0,0.535,0.078)*0.647;
  return warm * (shape * max(0.0,average));
}

// The little raised H4 mark on the 601. Work in millimetres and
// soften the sides of each stroke over the projected pixel width.
float bulb_mark(vec2 p) {
  vec2 h = abs(p+vec2(4.05,0.0));
  float first = min(max(abs(h.x-2.28),h.y-3.54),max(h.x-2.28,h.y));
  vec2 q = p-vec2(3.84,0.0);
  float last = min(max(abs(q.x-1.6),abs(q.y+1.5)-2.08),
                   max(abs(q.x+0.07)-2.7,abs(q.y+0.71)));
  float diagonal = max(abs(q.x-0.387*q.y+2.48)*0.932,abs(q.y-1.40)-2.12);
  return min(first,min(last,diagonal)) - 0.58;
}

// Sealed beams and shaped headlight lenses. Trace a ray back from the
// viewer through pressed glass, then off the silvered paraboloid. The
// dimensions inside the unit use the reflector's half width as a unit.
vec3 headlight(vec2 q, vec3 view, vec3 face, float radius, float height, bool round_glass, bool yellow, bool stamped) {
  vec2 foot = fwidth(q);
  vec2 norm = vec2(1.0,height);
  float pixel = max(foot.x,foot.y*height);
  float bank = max(foot.x*radius*141.0,foot.y*3.15);
  float detail = 1.0-smoothstep(0.17,0.53,bank);
  vec3 average = vec3(0.0);
  if (detail < 1.0) {
    average = lamp_mean(q,view,height,round_glass,yellow,pixel);
    if (detail <= 0.0) return average;
  }
  vec2 aperture = q*norm;
  float rim = round_glass ? length(q) : max(abs(q.x),abs(q.y));
  // Across the upper bank, broad vertical prisms spread the
  // light. Shorter lower sections redirect it up the verge. The
  // rising step follows the diagonal in the round H4 lenses.
  float hand = round_glass ? 1.0 : -1.0;
  float wing = clamp(0.30*q.x*hand,-0.05,0.24);
  float ordinate = q.y - wing*(1.0-smoothstep(0.13,0.68,abs(q.y)));
  float band = ordinate + 0.06 - 0.024*q.x*q.x;
  float tier;
  vec2 groove;
  if (band > 0.42) {
    tier = 1.0;
    groove = vec2(q.x*radius*118.0,(band-0.42)*2.3);
  } else if (band > 0.0) {
    tier = 0.0;
    groove = vec2(q.x*radius*89.0,band/0.42);
  } else if (band > -0.31) {
    tier = -1.0;
    groove = vec2(q.x*radius*141.0+0.5,band/0.31);
  } else {
    tier = -2.0;
    groove = vec2(q.x*radius*113.0,(band+0.31)*1.62);
  }
  float wide = smoothstep(0.40,1.30,abs(tier+0.46));
  float zone = mix(abs(q.x),length(q),0.38);
  float side = smoothstep(0.57,0.72,zone);
  float bend = 0.31*wide + 0.11*side;
  groove.x += bend*band*(q.x<0.0?-1.0:1.0);
  float glint_v = cos(6.283185*groove.x);
  float glint_h = cos(6.283185*groove.y);
  float flute_seam = smoothstep(0.83,1.0,glint_v);
  float row_seam = smoothstep(0.955,1.0,glint_h);
  float height_step = mix(0.036,0.071,wide);
  vec2 flute_slant = vec2(sin(6.283185*groove.x)*(0.126+0.24*wide+0.044*side),
                        (height_step*sin(6.283185*groove.y)+0.018*tier));
  float emboss = 0.0;
  if (stamped) {
    vec2 p = aperture*(radius*1000.0) - vec2(9.2,5.6);
    float aa = max(0.10,pixel*radius*480.0);
    float land = max(abs(p.x)-11.2,abs(p.y)-6.9);
    float smooth_glass = 1.0-smoothstep(-aa,aa,land);
    flute_slant *= 1.0-0.94*smooth_glass;
    glint_v *= 1.0-smooth_glass;
    glint_h *= 1.0-smooth_glass;
    row_seam *= 1.0-smooth_glass;
    flute_seam *= 1.0-smooth_glass;
    float stroke = min(abs(land)-0.25,bulb_mark(p));
    emboss = (1.0-smoothstep(-aa,aa,stroke))*(1.0-smoothstep(0.47,1.82,aa));
  }
  vec3 glass = refract(-view,face,1.0/1.521);
  vec3 inside = normalize(face + vec3(flute_slant,0.0));
  vec3 behind = refract(glass,inside,1.521);
  float through = smoothstep(0.12,0.29,-behind.z);
  vec3 ray = normalize(mix(vec3(0,0,-1),behind,through));

  // z = curve * (x²+y²) - depth. Solve for positive travel using
  // the conjugate root, stable on axis when the quadratic term is 0.
  float curve = round_glass ? 0.80 : 0.57;
  float depth = round_glass ? 0.915 : 0.87;
  vec3 p = vec3(aperture,0.0) + glass*0.062;
  float a = curve*dot(ray.xy,ray.xy);
  float b = 2.0*curve*dot(p.xy,ray.xy)-ray.z;
  float c = min(-0.0001,curve*dot(p.xy,p.xy)-depth-p.z);
  float disc = sqrt(max(0.0,b*b-4.0*a*c));
  float t = -2.0*c/max(0.0001,disc+b);
  vec3 hit = p + ray*min(4.0,t);
  vec3 n = normalize(vec3(-2.0*curve*hit.xy,1.0));
  vec3 bounce = reflect(ray,n);
  vec3 source = vec3(0.0,0.024,0.25/curve-depth);
  vec3 target = source-hit;
  vec3 miss = cross(target,bounce);
  float off = dot(miss,miss);
  float border = round_glass ? length(hit.xy) : max(abs(hit.x),abs(hit.y)/height);
  float bowl = 1.0-smoothstep(0.90,1.0,border);
  float clear = through*bowl*smoothstep(0.0,0.14,dot(target,bounce));

  // Direct reflection of the filament, the surrounding bulb, and
  // the shield in front of it. Keep the integrated beam when the
  // prisms have merged at a distance.
  float spread = mix(0.00087,0.0058,wide);
  float coil = exp(-off/spread);
  float bulb = 1.0/(1.0+53.0*off);
  // The throat around the bulb socket and a turned step at
  // the edge of the mirror show through the clear bands.
  float socket = smoothstep(0.13,0.21,length(hit.xy));
  float step_light = exp(-567.0*(border-0.752)*(border-0.752));
  float beam = (6.2*coil+1.42*bulb)*clear*socket;
  float ring = 0.49*step_light*smoothstep(0.15,0.76,abs(hit.y)+hit.x*0.23)*through;
  // The cap sits just ahead of the coil. It moves relative to
  // the beam as the view passes across the aperture.
  vec3 tip = source+vec3(0,0,0.118);
  vec3 radial = p + ray*dot(tip-p,ray) - tip;
  float cap = length(radial);
  float cover = (1.0-smoothstep(0.060,0.106,cap)) * through;
  float shell = exp(-920.0*(radial.y+0.013)*(radial.y+0.013)) * smoothstep(0.05,0.13,cap);
  float edge = exp(-1450.0*(cap-0.119)*(cap-0.119));
  float gap = length(cross(source-p,ray));
  float direct = 12.4*exp(-65.0*gap*gap)*through;
  float seat = exp(-623.0*(rim-0.826)*(rim-0.826));
  float radius2 = dot(q,q);
  float scatter = 0.035 + 0.26*seat + (0.47+0.44*bowl)/(1.0+2.35*radius2);
  float shine = scatter + direct + beam + ring + edge*through;
  shine = mix(shine, 0.185+0.5*shell+0.58*edge, 0.874*cover);
  shine *= 1.0-0.91*smoothstep(0.83,0.97,rim);
  float ribs = 0.954 - 0.16*glint_v - 0.073*glint_h;
  float seams = (1.0-0.39*flute_seam)*(1.0-0.51*row_seam);
  float rim_light = 1.0-smoothstep(0.002,0.048,abs(rim-0.917));
  vec3 warm = mix(vec3(1.0,0.58,0.22),vec3(1.0,0.84,0.56),smoothstep(0.4,4.0,shine));
  if (yellow) warm = vec3(1.0,0.52,0.045)*0.63;
  float flare = exp(-24.0*radius2);
  vec3 ring_wall = vec3(0.73,0.82,1.0)*(0.022+0.27*rim_light);
  vec3 light = warm * (shine*ribs*seams+0.21*flare) + ring_wall;
  light = mix(light,0.074*warm + ring_wall,emboss*0.93);
  return mix(average,light,detail);
}
#endif
