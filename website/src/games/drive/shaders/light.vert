// The lighting pass covers the screen with a single triangle. Reduce
// the local cube here, three times per frame, independently of how
// many painted pixels the camera sees. No render target or readback.
out vec2 uv;
#ifndef LOW_COST
uniform samplerCube mirror;

// The first polynomial stores RGB irradiance divided by pi. The
// second stores how its luminance changes per metre in x, y and z.
flat out mat3x4 sky_linear[2];
flat out mat3x4 sky_curve[2];
flat out vec3 sky_cap[2];

struct LightField {
  mat3x4 linear;
  mat3x4 curve;
  vec3 cap;
};

// First three bands of max(0,cosine), expanded as a polynomial of
// the receiving normal. K(t) = 1/4 + t/2 + 5/16 * (3t^2-1)/2.
// Use nz^2 = 1 - nx^2 - ny^2 so nine coefficients suffice.
void add_light(inout LightField field, vec3 d, vec3 energy) {
  vec4 a = vec4(0.09375+0.46875*d.z*d.z,0.5*d);
  vec4 b = 0.46875*vec4(2.0*d.xyz*d.yzx,d.x*d.x-d.z*d.z);
  field.linear += outerProduct(a,energy);
  field.curve += outerProduct(b,energy);
  field.cap += 0.46875*(d.y*d.y-d.z*d.z)*energy;
}

float brightness(vec3 c) {
  return dot(c,vec3(0.2126,0.7152,0.0722));
}

// A nearby silhouette moves farther across the sky as the receiver
// moves. The nearer side of an edge sets its angular speed. Each
// edge contributes the change in radiance times its angular length
// along the tangent normal. Clamp range for the local road plane.
void edge_light(inout LightField change, vec3 axis, vec3 d, vec3 step_axis, float u,
                vec4 current, float level) {
  bool boundary = u>0.5;
  vec3 edge = d+0.25*step_axis;
  // Across a seam, turn onto the adjacent face to reach its texel centre.
  vec3 next = edge+0.25*(boundary ? -axis : step_axis);
  vec4 other = textureLod(mirror,next,level);
  float inverse = min(0.35,max(abs(current.a),abs(other.a)));
  float delta = brightness(other.rgb-current.rgb)*inverse;
  // Each cell is 1/2 unit wide. Both faces visit a shared edge.
  float breadth = (boundary ? 0.25 : 0.5)/(PI*dot(edge,edge));
  vec3 normal = step_axis-axis*(u+0.25);
  // The four-by-four average softens depth jumps at branches.
  // Restore some of that contrast in the spatial derivative.
  add_light(change,normalize(edge),normal*(1.15*delta*breadth));
}

void sample_woods() {
  LightField sky = LightField(mat3x4(0.0),mat3x4(0.0),vec3(0.0));
  LightField change = sky;
  float level = log2(float(textureSize(mirror,0).x))-2.0;
  for (int face=0; face<6; ++face) {
    vec3 axis = vec3(face%2==0?1.0:-1.0,0,0);
    if (face>=4) axis=axis.yzx;
    else if (face>=2) axis=axis.zxy;
    vec3 x = abs(axis.zxy);
    vec3 y = abs(axis.yzx);
    for (int i=0; i<16; ++i) {
      vec2 tile = vec2(ivec2(i%4,i/4))*0.5-0.75;
      vec3 d = axis+tile.x*x+tile.y*y;
      vec4 c = textureLod(mirror,d,level);
      // Exact solid angles divided by pi for the three possible
      // rectangles. Sum atan(xy/sqrt(1+x^2+y^2)) at their corners.
      float area = abs(tile.x)==abs(tile.y)
        ? (abs(tile.x)<0.5 ? 0.064094217 : 0.025928119) : 0.038322166;
      add_light(sky,normalize(d),c.rgb*area);
      edge_light(change,axis,d,x,tile.x,c,level);
      edge_light(change,axis,d,y,tile.y,c,level);
      if (tile.x < -0.5) edge_light(change,axis,d,-x,-tile.x,c,level);
      if (tile.y < -0.5) edge_light(change,axis,d,-y,-tile.y,c,level);
    }
  }
  sky_linear[0]=sky.linear;
  sky_curve[0]=sky.curve;
  sky_cap[0]=sky.cap;
  sky_linear[1]=change.linear;
  sky_curve[1]=change.curve;
  sky_cap[1]=change.cap;
}
#endif

void main() {
  uv = vec2(gl_VertexID == 1 ? 2.0 : 0.0, gl_VertexID == 2 ? 2.0 : 0.0);
  gl_Position = vec4(uv * 2.0 - 1.0, 0.0, 1.0);
#ifndef LOW_COST
  sample_woods();
#endif
}
