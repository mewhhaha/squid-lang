uniform sampler2DArrayShadow shadows;
out vec2 across;
flat out vec2 shift;
flat out vec4 glow_of_drop;
#ifdef REBOUND
flat out vec3 centre;
flat out vec4 contact;
flat out vec4 shape;
flat out vec3 direct;
#endif

// Stretch the image of the bead between the two ends of the exposure.
// A fast or unresolved streak spreads light over more pixels. Backlit
// drops scatter towards the driver, and braking cars tint them red.
void streak(vec3 at,vec4 now,vec4 tail,float diameter,float alpha,float sky,bool splash) {
  vec2 trail = (now.xy/now.w-tail.xy/max(0.06,tail.w))*size.xy*0.5;
  float pixels = length(trail);
  vec2 axis = pixels>0.001 ? trail/pixels : vec2(0,-1);
  vec2 corner = vec2(gl_VertexID%2,gl_VertexID/2)*2.0-1.0;
  float height = length(vec3(lens_still[0].y,lens_still[1].y,lens_still[2].y))*size.y*0.5;
  float width = diameter*height/now.w;
  float spread = splash ? 0.80+0.44*width : 0.93+0.38*width+0.5/now.w;
  vec2 offset = (axis*corner.y + vec2(axis.y,-axis.x)*corner.x)*spread;
  gl_Position = corner.y>0.0 ? now : tail;
  gl_Position.xy += 2.0*offset*size.zw*gl_Position.w;
  across = corner;
#ifdef REBOUND
  centre = at;
  shape = vec4(axis,0.5*pixels,0.5*width);
#endif
  shift = 0.5*((lens*vec4(at,1)).xy-now.xy)/now.w;
  float far = length(at);
  float forward = max(0.0,dot(at/far,sun.xyz));
  vec3 colour = from_above(vec3(0,1,0))*sky;
  vec3 ray = SUN*sunlight(shadows,at,far);
#ifdef REBOUND
  direct = ray;
#endif
  colour += ray*((splash ? 0.23 : 0.12)+1.6*pow(forward,27.0));
  colour += (splash ? 6.5 : 8.5)*spray_light(shadows,eye.xyz+at);
  float coverage = min(1.0,width/spread)*inversesqrt(1.0+pixels/(1.2+width));
  glow_of_drop = vec4(colour,alpha*coverage);
}
