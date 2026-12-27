in vec2 offset;
flat in vec4 wave;
flat in vec2 shape;
layout(location = 0) out vec2 layer;

float spray_noise(vec2 p) {
  vec2 i = floor(p), q = fract(p);
  q = q*q*(3.0-2.0*q);
  return mix(mix(hash12(i),hash12(i+vec2(1,0)),q.x),
             mix(hash12(i+vec2(0,1)),hash12(i+vec2(1,1)),q.x),q.y);
}

void main() {
  float r = length(offset);
  vec2 d = offset/max(0.001,r);
  float t = wave.w;
  float seed = wave.z*92.07;
  float speed = dot(wave.xy,d);
  float theta = atan(d.y,d.x+1e-6);
  float base = shape.x/(0.13+0.87*sqrt(clamp(3.1*t,0.0,1.0)));
  float force = smoothstep(13.0,51.0,base);
  // A larger wall of water tears into threads and pockets of air.
  // Advect the breaks with the moving front.
  vec2 flow = offset/shape.x;
  vec2 q = flow * (0.267*base)+seed;
  float broad = spray_noise(d*5.31+seed);
  float line = spray_noise(d*12.7-seed);
  float foam = spray_noise(q+vec2(0.0,2.0*t));
  float shiver = 0.53*sin(theta*5.0+seed)+0.4*cos(theta*9.0-seed);
  float lobes = sin(11.0*theta+seed+0.9*shiver);
  float fingers = max(0.0,lobes);
  float crest = shape.x * (0.94 + 0.24*speed + 0.103*shiver+0.31*(broad-0.5));
  float pull = smoothstep(0.19,1.0,t);
  float spike = fingers*fingers*(0.092+pull*0.34);
  spike += force * (line-0.55)*0.34;
  float dist = r - crest * (1.0+spike-0.59*pull*pull);
  float width = 0.77 + 0.061*shape.x;
  float rim = max(0.0,1.0-dist*dist/(width*width));
  float broken = smoothstep(0.19,0.87,t);
  float edge = max(0.0,0.51 + 0.67*speed + 0.25*shiver + 0.32*lobes + 0.66*broad);
  float edgeBreak = smoothstep(0.36,0.88,foam);
  float height = rim*rim*max(0.0,edge-broken*0.95)*mix(1.0,edgeBreak,0.98*force);
  float lid = 1.0-smoothstep(-width,0.6*width,dist);
  float trail = smoothstep(0.29,0.87,r/crest);
  height += 0.06*lid*(1.0-t)*(1.0+force*(0.35*foam-0.18)*trail);
  float spray = smoothstep(0.54,0.92,r/crest)*(1.0-smoothstep(0.98,1.48,r/crest));
  float flecks = max(0.0,foam-0.76);
  height += 2.0*force*spray*flecks;
  height *= shape.y * (1.0-smoothstep(0.32,1.0,t));
  height /= 2.4;
  // The muddy film is mottled. Streaks originate in the same
  // fingers that throw water off the rim.
  float mud = max(0.0,-wave.z);
  float load = mix(0.11,1.35,smoothstep(0.25,0.80,foam+0.32*line-0.16));
  layer = vec2(height,height*mud*load);
}
