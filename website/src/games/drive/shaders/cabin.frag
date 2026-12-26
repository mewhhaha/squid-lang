in vec3 position;
in vec3 facing;
in vec3 local;
in vec3 colour;
in vec2 skin;
flat in uvec4 made;
uniform mat3 basis;
uniform vec2 cluster;
uniform vec4 driver;
uniform sampler2D instruments;
uniform sampler2D grain;
uniform sampler2D soil;
uniform samplerCube mirror;
uniform sampler2D metered;
uniform sampler2DArrayShadow shadows;
layout(location = 0) out vec4 result;

vec3 world(vec3 v) { return basis * vec3(v.xy, -v.z); }

void main() {
  vec3 n = normalize(facing);
  vec3 v = normalize(-position);
  vec3 base = colour;
  float rough = float(made.x) / 255.0;
  float metal = float(made.y) / 255.0;
  uint kind = made.z;
  vec2 st = local.xy + local.z * vec2(0.43,0.89);
  vec3 grit = texture(grain, st / 148.0).rgb - 0.5;
  float occlusion = 0.9;
  if (kind == 1u || kind == 3u) {
    // Mottled suede and the nap of the steering wrap.
    vec3 nap = texture(soil, st / 68.0).rgb - 0.5;
    base *= 1.0 + nap.b * 0.42 + grit.b * 0.24;
    n = normalize(n + nap * 0.065 + grit * 0.047);
    if (kind == 1u) {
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
    vec3 nap = texture(soil, uv * vec2(3.0,1.9)).rgb - 0.5;
    float seam;
    if (kind == 8u) {
      seam = abs(u-0.18 + 0.04*sin(8.0*t));
      base = mix(base, red, smoothstep(0.15,0.19,u+0.04*sin(8.0*t)));
      // Leather patches over knuckles, quick release wrist strap and piping.
      if (t < 0.26) {
        base = red * (0.50 + smoothstep(0.15,0.26,t)*0.28);
        if (abs(t - 0.20)<0.013 || abs(t - 0.045)<0.012) base = ivory;
        if (u < 0.105 && abs(t-0.126)<0.056) base = vec3(0.017);
      } else {
        vec2 mesh = fract(uv * vec2(38.0,20.0)) - 0.5;
        if (dot(mesh,mesh)<0.034) base *= 0.31;
        float mark = abs(uv.x - 0.48 - 0.31*(t-0.57));
        if (t>0.46 && t<0.665 && mark<0.079 && abs(mark-0.028)>0.012)
          base = mark < 0.027 ? red : ivory;
        base *= 0.79+0.21*smoothstep(0.8,0.9,t);
      }
    } else if (kind == 9u) {
      seam = min(abs(u-0.24),abs(t-0.24));
      if (u<0.06 || abs(t-0.195)<0.035) base = red;
      if (abs(t-0.149)<0.01 || abs(u-0.073)<0.009) base = ivory;
      base *= 0.55 + 0.5*smoothstep(0.015,0.12,t);
    } else {
      seam = abs(u-0.26);
      if (made.w == 0u && t<0.45) base = mix(red,ivory,smoothstep(0.16,0.21,t));
      if (made.w > 0u) {
        float edge = t - 0.35 + 0.095*cos(uv.x*2.0*PI);
        base = mix(red*0.68,base,smoothstep(-0.02,0.02,edge));
        if (abs(edge)<0.013) base = ivory*0.7;
        float crease = abs(t - 0.676 + 0.058*sin(uv.x*2.0*PI));
        base *= 0.66 + 0.34*smoothstep(0.0,0.027,crease);
      }
      base *= 0.45 + 0.47 * (1.0-smoothstep(0.12,0.34,u));
    }
    base *= (0.43 + 0.57*smoothstep(0.0,0.014,seam)) * (1.0 + nap.r*0.42);
    if (abs(seam-0.013) < 0.003 && fract(t*27.0)<0.56) base += 0.16*ivory;
    n = normalize(n + nap * 0.13);
  }

  if (kind == 7u) {
    vec2 p = local.xy;
    // Enamel rally crest in the horn button.
    float ring = abs(length(p)-22.0);
    if (ring < 1.1) base = vec3(0.51,0.37,0.12);
    float stripe = abs(p.x - 0.58*p.y);
    if (abs(p.y)<8.0 && stripe<10.0 && abs(stripe-2.0)>1.2) {
      base = p.x-0.58*p.y < 0.0 ? vec3(0.84,0.09,0.022) : vec3(0.9,0.65,0.22);
    }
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
    float brightness = 0.91 + 0.035 * sin(skin.y * 690.0);
    vec3 glass = env * fresnel * exposure * 0.76 + vec3(0.004,0.007,0.010);
    glass += vec3(0.024,0.029,0.036) * smoothstep(0.60, 1.35, skin.y + skin.x * 0.32);
    result = vec4(sqrt(glass + lcd * lcd * brightness * smoothstep(0.0,0.05,bezel)),1.0);
    return;
  }
  if (kind == 6u) {
    float stepAt = float(made.w) / 255.0;
    vec3 lamp = mix(vec3(0.23,1.0,0.54),vec3(1.0,0.57,0.03),step(0.55,stepAt));
    if (stepAt > 0.80) lamp = vec3(1.0,0.16,0.02);
    float lit = step(mix(cluster.y * 0.47, cluster.y - 450.0, stepAt), driver.z);
    if (start_lights > 0.0) {
      lamp = vec3(1.0,0.10,0.04);
      lit = step(stepAt * 4.0 + 0.5, start_lights);
    }
    if (start_lights < 0.0) {
      lamp = vec3(0.23,1.0,0.54);
      lit = 1.0;
    }
    result = vec4(lamp * (0.18 + 0.82 * lit),1.0);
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
  // The pillar casts a broad diagonal shadow across the padded brow.
  vec3 toward = transpose(basis) * light;
  float pillar = position.x + toward.x * 295.0 + (645.0 - position.z * 0.16) * cluster.x;
  sunlit *= mix(0.14,1.0,smoothstep(40.0,99.0,abs(pillar)));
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
  if (kind >= 8u && kind <= 10u) {
    c += base * (0.22+0.3*grit.b) * (1.0 - nv);
    c *= 0.72 + 0.28 * smoothstep(0.0,0.85,n.y);
  }
  c += base * 0.23 * (1.0 - nv);
  vec3 srgb = pow(film(c * exposure * 1.42), vec3(0.455));
  float dust = hash12(floor(st * 1.5)) - 0.5;
  result = vec4(srgb + dust * 0.027 + vec3(0.014,0.016,0.022),1.0);
}
