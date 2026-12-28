// The only panes still facing the driver after the road has been
// resolved. Water is fixed to each door, even under opposite lock.
in vec3 at;
in vec3 local;
in vec3 facing;
in vec3 face_local;
in vec2 skin;
uniform mat4 model;
uniform vec4 badge;
uniform vec4 sweep;
uniform float airflow;
uniform float pupil;
uniform highp sampler2D depths;
uniform sampler2D clouds;
uniform sampler2D sharp;
layout(location = 0) out vec4 light;

// Bounds in the metric coordinates of the window. An adjacent cell
// may send a bead to the edge of this one. The closest possible centre
// is 0.18 cells in, and even the tallest bead stretches by at most 1/0.77.
bool touches_dew(vec2 p, vec2 extent, float px) {
  vec2 grid = p*51.0;
  vec2 f = fract(grid);
  vec2 limit = (extent+(0.00192+px)*vec2(1.0,1.30))*51.0;
  if (any(lessThanEqual(min(f,1.0-f)+0.18,limit))) return true;
  vec2 q = f-0.18-0.64*vec2(hash12(floor(grid)),hash12(floor(grid)+2.17));
  return all(lessThanEqual(abs(q),limit));
}

bool touches_run(vec2 p, vec2 extent, float px, float travel) {
  float g = p.x/0.048;
  float edge = min(fract(g),1.0-fract(g))*0.048;
  // Nearest adjacent centre minus peak excursion and cap radius.
  if (edge+0.0030 <= extent.x+px) return true;
  float lane = floor(g);
  float h = hash12(vec2(lane,3.83));
  float bend = 36.0*p.y+37.0*h;
  float x = p.x - (lane+0.26+0.48*h)*0.048 + run_offset(bend);
  // The maximum slope of the winding centre line is below 0.495.
  float span = extent.x+0.495*extent.y+px;
  if (abs(x) > 0.0036+span) return false;
  float path = run_phase(p.y,travel,h);
  float s = mod(path,0.162);
  if (min(s,0.162-s) <= extent.y) return true;
  float code = hash12(vec2(lane,floor(path/0.162)));
  float y = s-0.030-0.043*code;
  float r = 0.00148+code*0.00212;
  return abs(x) <= r+span && y >= -extent.y-(r+px)/0.87
    && y <= extent.y+max(0.018+0.059*code,(r+px)/0.43);
}

bool touches_water(vec2 p, float px, mat2 footprint, vec2 track) {
  // The two row lengths of the projected disk bound every sample.
  mat2 projection = transpose(footprint);
  vec2 r = vec2(length(projection[0]),length(projection[1]))+0.00001;
  if (touches_dew(p,r,px) || touches_run(p,r,px,eye.w*0.071)) return true;
  if (airflow <= 2.0) return false;
  vec2 normal = vec2(-track.y,track.x);
  return touches_run(vec2(dot(p,normal),dot(p,track)),
    vec2(length(projection*normal),length(projection*track))+0.00001,px,0.0043*sweep.w);
}
vec3 drop_source(vec2 p, vec2 shift) {
  return textureLod(sharp,p,0.0).rgb;
}

vec4 collect_drop(vec2 st, vec2 motion, float px, vec3 incoming, vec3 inside, mat3 axes) {
  vec4 water = side_water(st,px,motion,airflow,sweep.w);
  if (water.z <= 0.001) return vec4(0);
  vec2 slope = clamp(water.xy,vec2(-1),vec2(1));
  vec3 cap = normalize(axes*vec3(slope,1.0));
  vec3 c = drop_light(gl_FragCoord.xy*size.zw,incoming,axes[2],inside,cap,slope);
  return vec4(c,1.0)*(water.z*0.81);
}

void main() {
  float depth = texelFetch(depths,ivec2(gl_FragCoord.xy),0).r;
  if (gl_FragCoord.z > depth+0.000001) discard;
  // Both faces and both cameras must sample the same film in metres.
  vec3 plane = normalize(face_local);
  vec3 across = normalize(cross(vec3(0,1,0),plane));
  vec3 high = cross(plane,across);
  mat3 axes = mat3(model)*mat3(across,high,plane);
  vec2 st = vec2(dot(local,across),dot(local,high)) + vec2(badge.w*0.119,plane.z*1.35);
  float px = max(0.000075,0.42*length(fwidth(st)));
  vec2 motion = vec2(-0.987*sign(plane.x),0.16);
  vec3 d = normalize(at);
  vec3 n = axes[2];
  vec3 inside = refract(d,-n,1.0/WATER_INDEX);
  vec4 wet = collect_drop(st,motion,px,d,inside,axes);
  if (pupil > 0.0) {
    vec3 right = normalize(unlens[0].xyz);
    vec3 up = normalize(unlens[1].xyz);
    float range = abs(dot(at,normalize(cross(right,up))));
    float r = pupil*clamp(1.0-range/(9.0+0.42*abs(airflow)),0.0,1.0);
    mat2 ellipse = pupil_axes(d,max(0.10,dot(n,d)),axes,right,up)*r;
    if (wet.a > 0.0 || touches_water(st,px,ellipse,motion)) {
      for (int i=0; i<6; ++i) {
        vec2 shift = ellipse*disk[i];
        wet += collect_drop(st+shift,motion,px,d,inside,axes);
        wet += collect_drop(st-shift,motion,px,d,inside,axes);
      }
      wet /= 13.0;
    }
  }

  // Blend a premultiplied integral. A dry ray leaves the passing
  // scenery's shutter blur in place behind the dark cabin reflection.
  vec3 bow = normalize(n+axes[0]*(skin.x-0.5)*0.17+axes[1]*(local.y-1.07)*0.36);
  float fresnel = 0.062+0.938*pow(1.0-clamp(dot(bow,d),0.0,1.0),5.0);
  float mist = textureLod(clouds,skin*vec2(5.2,1.3),0.0).r*(0.57+0.43*weather.x);
  float opacity = 0.055+0.38*fresnel+mist*0.037;
  vec3 reflected = textureLod(mirror,reflect(d,bow),0.28+mist*0.84).rgb*0.086;
  vec3 base = reflected*fresnel+opacity*vec3(0.004,0.011,0.016);
  vec4 colour = wet + (1.0-wet.a)*vec4(base,opacity);
  light = vec4(colour.rgb/colour.a,colour.a);
}
