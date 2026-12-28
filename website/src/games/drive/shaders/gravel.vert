// The same twelve corners serve all the stones. Deform them in local
// space before tumbling so a chip keeps its silhouette as it turns.
layout(location = 0) in vec4 pivot;
layout(location = 1) in vec4 particle;
layout(location = 2) in vec4 previous;
out vec3 local;
out vec3 at;
out vec3 radial;
flat out vec2 mineral;
out vec4 now;
out vec4 before;

const float a = 0.52573111;
const float b = 0.85065081;
const vec3 corners[12] = vec3[](
  vec3(-a,b,0),vec3(a,b,0),vec3(-a,-b,0),vec3(a,-b,0),
  vec3(0,-a,b),vec3(0,a,b),vec3(0,-a,-b),vec3(0,a,-b),
  vec3(b,0,-a),vec3(b,0,a),vec3(-b,0,-a),vec3(-b,0,a)
);

vec3 spin(vec3 p, vec3 axis, float angle) {
  float c = cos(angle);
  return p*c + cross(axis,p)*sin(angle) + axis*dot(axis,p)*(1.0-c);
}

void main() {
  float seed = particle.w;
  vec3 shape = fract(seed*vec3(79.283,51.326,19.445));
  float yaw = 2.0*PI*shape.x;
  vec3 axis = normalize(vec3(cos(yaw),shape.z-0.5,sin(yaw)));
  float stone = step(4.5,particle.x);
  float chip = fract(sin(53.71*float(gl_VertexID)+seed*727.83)*415.37);
  local = corners[gl_VertexID]*(0.78+0.29*chip);
  vec3 ratio = vec3(1.12,0.65+0.24*shape.y-0.12*stone,0.88+0.18*shape.z);
  vec3 centre = pivot.xyz - eye.xyz;
  float r = pivot.w*sqrt(particle.y*smoothstep(0.38,1.31,length(centre)));
  vec3 v = local*ratio*r;
  at = centre + spin(v,axis,particle.z);
  radial = spin(local/ratio,axis,particle.z);
  vec3 old = previous.xyz - eye.xyz + spin(v,axis,previous.w);
  mineral = vec2(stone,seed);
  now = lens_still*vec4(at,1);
  before = lens_before*vec4(old,1);
  gl_Position = lens*vec4(at,1);
}
