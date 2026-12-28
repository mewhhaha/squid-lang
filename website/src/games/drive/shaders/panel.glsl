// The faces of the dashboard instruments. The vertex pass tips the
// physical panels. In the fragment pass put a reflected ray through
// the same hinges in reverse. Positions here are millimetres.
const vec3 panel_offset = vec3(249.0,1107.0,-182.0);
const vec2 panel_pivot = vec2(-248.0,670.0);
const vec2 trip_pivot = vec2(-358.0,656.0);
const float panel_tilt = 0.13;
const vec3 trip_centre = vec3(trip_pivot.x,-236.0,trip_pivot.y);
const vec3 small_trip = vec3(-380.0,-197.0,663.0);
const float small_scale = 0.9;
float trip_tilt(bool columnShift) { return columnShift ? 0.37 : 0.22; }

mat2 rotation(float a) { return mat2(cos(a), sin(a), -sin(a), cos(a)); }

const float column_rake = 0.26;
vec3 steering_hub(float side) { return vec3(0.317*side,0.842,0.350); }
