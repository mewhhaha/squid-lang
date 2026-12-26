in vec2 mark;
flat in vec4 liquid;
layout(location=0) out vec2 layer;
void main(){
  float along=mark.x;
  float across=mark.y*liquid.y;
  float radius=liquid.x+across;
  float warp=sin(liquid.x*3.47+along*6.28);
  float flute=sin(radius*1.11+0.87*sin(radius*0.79)+0.41*warp);
  float edge=1.0-smoothstep(0.06,1.0,abs(mark.y+0.093*warp));
  float lengthwise=smoothstep(0.0,0.09,along)*(1.0-smoothstep(0.08,1.0,along));
  float strength=liquid.z * edge * lengthwise * (0.73+0.27*flute);
  layer=vec2(0.048-0.017*liquid.w,0.065*liquid.w)*strength;
}
