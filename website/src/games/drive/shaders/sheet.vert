// Pair two samples of a tyre path. Adjacent strips share their end
// points and exact ages even as the tyre turns and the road climbs.
layout(location = 0) in vec4 rootA;
layout(location = 1) in vec4 velocityA;
layout(location = 2) in vec4 rootB;
layout(location = 3) in vec4 velocityB;
uniform sampler2DArrayShadow shadows;
uniform sampler2D clouds;
out vec3 at;
out vec3 source;
out vec3 flight;
out vec4 lighting;

void main() {
  bool first = (gl_VertexID & 1) == 0;
  vec4 origin = first ? rootA : rootB;
  vec4 kick = first ? velocityA : velocityB;
  float t = kick.w;
  float level = float(gl_VertexID / 2) * 0.125;
  float gust = textureLod(clouds,origin.xz*1.67,0.0).b;
  // Analytic flight with linear drag. The low jets spread fastest.
  // The thinner rim is carried upwards and curls back over the fan.
  float drag = 2.7;
  float travel = (1.0-exp(-drag*t))/drag;
  float high = kick.y * (0.18 + 0.90*level) * (0.81 + 0.46*gust);
  vec2 low = kick.xz * (1.04-0.44*level*level) * travel;
  float lift = high * travel + 9.81/drag * (travel-t);
  at = origin.xyz-eye.xyz + vec3(low.x,lift,low.y);
  source = origin.xyz;
  flight = vec3(level,t,origin.w);
  lighting = vec4(spray_light(shadows,eye.xyz + at),sunlight(shadows,at,length(at)));
  gl_Position = lens * vec4(at,1);
}
