in vec3 local;
in vec3 ray;
in vec3 spray;
in vec3 ambient;
uniform samplerCube mirror;
layout(location = 0) out vec4 light;
void main() {
  float across = local.x, travel = local.y, pixel = local.z;
  // Texture coordinates follow the water released from the nozzle.
  // Corrugations become separate ligaments and bright beads as the
  // stream breaks up over its last few centimetres.
  float flow = spray.x*861.0 + spray.y*31.0;
  float torn = smoothstep(0.15,0.96,travel);
  float ripple = sin(flow*2.7)*0.46 + sin(flow*5.1)*0.37;
  float radius = (0.00032 + 0.00076*torn) * (1.0 + ripple*torn*0.58);
  float spread = max(pixel,radius);
  float core = (1.0-smoothstep(0.0,spread+0.44*pixel,abs(across)))*radius/spread;
  core *= 1.0-torn*(0.47+0.42*sin(flow*1.35));
  vec2 cell = vec2(flow,across*680.0);
  float seed = hash12(floor(cell));
  vec2 offset = fract(cell)-0.5+0.31*vec2(sin(seed*127.0),cos(seed*196.0));
  float mist = (1.0-smoothstep(0.12,0.39+min(0.24,pixel*170.0),length(offset)));
  mist *= smoothstep(0.28,0.76,seed)*torn*(1.0-smoothstep(0.0,0.001+0.013*travel*travel,abs(across)));
  float alpha = (0.71*core + 0.44*mist)*spray.z;
  alpha *= 1.0-smoothstep(6.0,16.0,length(ray));
  if (alpha < 0.002) discard;
  vec3 view = normalize(ray);
  vec3 normal = normalize(-view+vec3(ripple,0.72+seed,0.2*sin(flow)));
  vec3 sky = textureLod(mirror,reflect(view,normal),2.1).rgb;
  vec3 scatter = ambient*vec3(0.91,0.96,1.0)*(0.58+0.85*seed);
  light = vec4(sky*0.53 + scatter, min(0.86,alpha));
}
