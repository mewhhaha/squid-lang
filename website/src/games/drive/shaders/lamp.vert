// The damp air softens a visible filament. Sample across the lens so
// the glow goes out gradually when another car passes in front of it.
uniform highp sampler2D depths;
uniform vec4 light_size[6];
uniform vec4 lamp_pair[6];
out vec2 spot;
flat out vec3 power;
flat out float headlamp;

float visibility(vec2 uv, float target) {
  float depth = textureLod(depths,uv,0.0).r;
  float z = 1.0 / max(0.00001, unlens[2].w * (depth * 2.0 - 1.0) + unlens[3].w);
  return smoothstep(target - 0.26, target - 0.09, z);
}
void main() {
  int i = gl_InstanceID / 8;
  int lamp_id = gl_InstanceID % 8;
  bool front = lamp_id < 2;
  bool backing = lamp_id == 4 || lamp_id == 5;
  bool lower = lamp_id >= 6;
  bool stacked = stop_lens[i].x > 0.0;
  float sign_x = (gl_InstanceID & 1) == 0 ? 1.0 : -1.0;
  float sign_z = front ? 1.0 : -1.0;
  vec3 axis = heading[i].xyz;
  vec3 up = upright[i].xyz;
  vec3 left = cross(up,axis);
  vec2 lamp = front ? lamps[i].xy : lower ? stop_lens[i].zw : lamps[i].zw;
  vec2 reach = front ? mounts[i].xy : lower ? stop_lens[i].xy : mounts[i].zw;
  float length_z = sign_x > 0.0 ? reach.x : reach.y;
  vec3 at = cars[i].xyz - eye.xyz + sign_z * axis * length_z
          + left * lamp.x * sign_x + up * lamp.y;
  if (backing) {
    vec3 clear = clear_source(i,lamp_id-4);
    at = cars[i].xyz-eye.xyz + left*clear.x + up*clear.y + axis*clear.z;
  }
  vec4 q = lens * vec4(at,1.0);
  float facing = -dot(normalize(at), front ? beam_axis(i,axis,left) : -axis);
  spot = vec2(gl_VertexID % 2,gl_VertexID / 2) * 2.0 - 1.0;
  headlamp = front ? 1.0 : 0.0;
  bool dark = backing && (reversing[i].w<0.0001 || (lamp_id==4 && reversing[i].x<0.0));
  dark = dark || (lower && (!stacked || cars[i].w < 0.0001));
  if (dark || facing < 0.12 || q.w < 0.8 || q.w > 105.0 || any(greaterThan(abs(q.xy), vec2(q.w)))) {
    gl_Position = vec4(3,3,3,1);
    power = vec3(0);
    return;
  }
  vec2 uv = q.xy / q.w * 0.5 + 0.5;
  float focal = length(vec3(lens[0].y,lens[1].y,lens[2].y)) * size.y * 0.5;
  float pixels = focal / q.w;
  vec2 extent = 0.75 * (backing ? clear_lens[i].zw : front ? light_size[i].xy
                                 : lower ? lamp_pair[i].zw : light_size[i].zw);
  vec2 stepBy = max(vec2(0.8),pixels*extent)*size.zw;
  float visible = 2.0 * visibility(uv,q.w);
  visible += visibility(uv + vec2(stepBy.x,0.0),q.w);
  visible += visibility(uv - vec2(stepBy.x,0.0),q.w);
  visible += visibility(uv + vec2(0.0,stepBy.y),q.w);
  visible += visibility(uv - vec2(0.0,stepBy.y),q.w);
  float near = smoothstep(0.12,0.61,facing);
  float beam = smoothstep(0.68,0.996,facing);
  float stop = !stacked || lower ? cars[i].w : 0.0;
  float red = (lower ? 0.0 : 0.17) + 0.65 * stop;
  float intensity = front ? 0.45 + 1.07 * beam * beam : red;
  float falloff = 1.0 / (1.0 + q.w * q.w * 0.0015);
  if (front && i == 0) intensity *= pod_axis.z;
  if (backing) intensity = 0.58*reversing[i].w;
  vec3 colour = backing ? reverse_colour(reversing[i].w)
              : front ? vec3(1.0,0.70,0.34) : vec3(1.0,0.013,0.006);
  power = colour *
    (visible / 6.0 * near * intensity * falloff * (1.0 - smoothstep(64.0,105.0,q.w)));
  power *= haze(normalize(at),length(at));
  float radius = min(size.y * 0.23, pixels * (front ? 0.61 : 0.48) + size.y * 0.027);
  gl_Position = vec4(q.xy / q.w + spot * radius * size.zw * 2.0,0,1);
}
