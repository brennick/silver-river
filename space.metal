#include <metal_stdlib>
using namespace metal;

struct U {
  float4 R, Up, F;     // camera axes in galactic coordinates; w = oxygen brightness, softness of the map in pixels, 0
  float4 pos;          // camera position in light years; w = softening distance
  float4 lens;         // tan(half width), tan(half height), exposure, vignette
  float4 sky;          // map brightness, gas brightness, star brightness, glow
  float4 star;         // star width in pixels, wing exponent, colour strength, lift for bright stars
  float4 look;         // black point, stretch, saturation, line opacity
  float4 tone;         // white balance (rgb), contrast
  uint4 dims;          // width, height, frame, 0
};
constexpr sampler tri(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear, max_anisotropy(8));
constexpr sampler lin(coord::normalized, address::clamp_to_edge, filter::linear);
static float h2(int2 p, uint s) { uint n = uint(p.x) * 0x9E3779B1u ^ uint(p.y) * 0x85EBCA77u ^ s * 0xC2B2AE3Du; n ^= n >> 15; n *= 0x2C1B3C6Du; n ^= n >> 12; n *= 0x297A2D39u; n ^= n >> 15; return float(n) * 2.3283064e-10; }

// The maps are plate carree, cut into four slices with a 64-pixel overlap so filtering never sees a seam.
constant float SLW = 8320, PAD = 64, INNER = 8192;
static float3 raydir(constant U& u, float2 px) { float2 q = (px / float2(u.dims.xy) * 2 - 1) * float2(1, -1) * u.lens.xy; return normalize(u.F.xyz + q.x * u.R.xyz + q.y * u.Up.xyz); }
static float2 lonlat(float3 d) { return float2(0.5 - atan2(d.y, d.x) / (2 * M_PI_F), 0.5 - asin(clamp(d.z, -1.0, 1.0)) / M_PI_F); }
static float wrapd(float x) { return x - round(x); }

constant float2 TAP[4] = {float2(-0.125, -0.375), float2(0.375, -0.125), float2(0.125, 0.375), float2(-0.375, 0.125)};
kernel void render_sky(texture2d_array<float> S [[texture(0)]], texture2d_array<float> G [[texture(1)]], texture2d<float, access::write> O [[texture(2)]], constant U& u [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
  float2 p = float2(g) + 0.5, a = lonlat(raydir(u, p)), ax = lonlat(raydir(u, p + float2(1, 0))), ay = lonlat(raydir(u, p + float2(0, 1)));
  float2 dx = float2(wrapd(ax.x - a.x), ax.y - a.y), dy = float2(wrapd(ay.x - a.x), ay.y - a.y);
  float3 c = 0; float2 gas = 0;
  for (int k = 0; k < 4; k++) {   // four taps in a rotated square: steadier than one, and still sharp
    float2 o = TAP[k] * u.Up.w;
    float2 t = a + o.x * dx + o.y * dy; float x = fract(t.x) * 4; uint sl = min(uint(x), 3u); float2 uv = float2(((x - sl) * INNER + PAD) / SLW, t.y); float2 sc = float2(4 * INNER / SLW, 1);
    c += S.sample(tri, uv, sl, gradient2d(dx * sc * 0.6 * u.Up.w, dy * sc * 0.6 * u.Up.w)).rgb;
    float v = (t.y - 0.25) * 2; float e = saturate(min(v, 1 - v) * 14);
    gas += e * G.sample(tri, float2(uv.x, v), sl, gradient2d(dx * sc * float2(1, 2) * 0.6, dy * sc * float2(1, 2) * 0.6)).xy; }
  c *= 0.25 * u.sky.x; gas *= 0.25;
  gas = max(gas - float2(3, 1), 0.0); float2 h = 140 * log(1 + gas / 140);   // faint haze off, bright cores held back
  c += u.sky.y * (h.x * float3(1.0, 0.135, 0.20) + h.y * u.R.w * float3(0.05, 0.75, 0.70));
  O.write(float4(max(c, 0.0), 1), g);
}

struct Star { packed_float3 dir; float dist; packed_float3 rgb; float mag; };
struct VO { float4 pos [[position]]; float size [[point_size]]; float3 col [[flat]]; float2 centre [[flat]]; float2 shape [[flat]]; };
// Nearby stars slide a little against the far ones. Beyond 400 light years they are pinned to the map, so clusters stay inside their nebulae.
static float3 seen(constant U& u, float3 dir, float dist) { float d = sqrt(dist * dist + u.pos.w * u.pos.w); return normalize(dir * d - u.pos.xyz * (1 - smoothstep(150.0, 400.0, dist))); }
vertex VO star_v(uint i [[vertex_id]], const device Star* st [[buffer(0)]], constant U& u [[buffer(1)]]) {
  Star s = st[i]; VO o; o.pos = float4(9, 9, 0, 1); o.size = 0; o.col = 0; o.centre = 0; o.shape = 0;
  float3 d = seen(u, float3(s.dir), s.dist); float z = dot(d, u.F.xyz); if (z < 0.2) return o;
  float2 q = float2(dot(d, u.R.xyz), dot(d, u.Up.xyz)) / z / u.lens.xy; if (any(abs(q) > 1.12)) return o;
  float m = s.mag; if (m < 5) m -= (5 - m) * u.star.w / (1 + 0.09 * (5 - m));   // lift the stars that draw the constellations, as a photographer's diffusion filter does
  float f = u.sky.z * exp2(-m * 1.3287713);
  float3 c = float3(s.rgb); c = max(mix(float3(1), c, u.star.z), 0.0); c /= dot(c, float3(0.229, 0.692, 0.079));
  float al = u.star.x, be = u.star.y, norm = (be - 1) / (M_PI_F * al * al), pk = f * norm * u.lens.z;   // Moffat profile, the shape real lenses give a star
  float r = clamp(al * sqrt(max(pow(max(pk / 0.0012, 1.0), 1 / be) - 1, 0.0)), 1.6 * al, 240.0);
  o.pos = float4(q, 0, 1); o.size = 2 * r + 1; o.col = c * f * norm; o.centre = (q * float2(1, -1) * 0.5 + 0.5) * float2(u.dims.xy); o.shape = float2(1 / (al * al), r); return o; }
fragment float4 star_f(VO v [[stage_in]], constant U& u [[buffer(1)]]) { float2 d = v.pos.xy - v.centre; float r2 = dot(d, d), e = saturate(1 - r2 / (v.shape.y * v.shape.y)); return float4(v.col * pow(1 + r2 * v.shape.x, -u.star.y) * e * e * (3 - 2 * e), 0); }

// Constellation figures: hairlines that stop short of each star
struct Line { uint a, b, group, pad; };
struct LO { float4 pos [[position]]; float2 t [[center_no_perspective]]; float len [[flat]]; float alpha [[flat]]; };
vertex LO line_v(uint i [[vertex_id]], uint k [[instance_id]], const device Star* st [[buffer(0)]], constant U& u [[buffer(1)]], const device Line* ln [[buffer(2)]], const device float* vis [[buffer(3)]]) {
  LO o; o.pos = float4(9, 9, 0, 1); o.t = 0; o.len = 0; o.alpha = 0; Line l = ln[k]; float w = vis[l.group]; if (w <= 0) return o;
  float2 p[2]; for (int j = 0; j < 2; j++) { Star s = st[j ? l.b : l.a]; float3 d = seen(u, float3(s.dir), s.dist); float z = dot(d, u.F.xyz); if (z < 0.2) return o; p[j] = (float2(dot(d, u.R.xyz), dot(d, u.Up.xyz)) / z / u.lens.xy * float2(1, -1) * 0.5 + 0.5) * float2(u.dims.xy); }
  float2 d = p[1] - p[0]; float L = length(d); d /= L; float hw = 3; float2 n = float2(-d.y, d.x), q = p[i & 1] + n * (i & 2 ? hw : -hw);
  o.pos = float4((q / float2(u.dims.xy) * 2 - 1) * float2(1, -1), 0, 1); o.t = float2(i & 1 ? L : 0, i & 2 ? hw : -hw); o.len = L; o.alpha = w; return o; }
fragment float4 line_f(LO v [[stage_in]], constant U& u [[buffer(1)]]) { float gap = u.dims.x / 4096.0 * 26, a = smoothstep(gap, gap * 1.8, min(v.t.x, v.len - v.t.x)), w = u.dims.x / 4096.0 * 1.4; return float4(float3(0.62, 0.78, 1.0) * v.alpha * u.look.w * a * exp(-v.t.y * v.t.y / (w * w)) / u.lens.z, 0); }

// Halos come only from stars inside the frame, so one would flash on as a bright star crossed the edge. Let it grow as the star moves in.
kernel void halo_source(texture2d<float> I [[texture(0)]], texture2d<float, access::write> O [[texture(1)]], uint2 g [[thread_position_in_grid]]) {
  float2 px = 1.0 / float2(I.get_width(), I.get_height()), uv = (float2(g) + 0.5) / float2(O.get_width(), O.get_height()); float3 c = 0; for (int k = 0; k < 4; k++) c += I.sample(lin, uv + (float2(k & 1, k >> 1) - 0.5) * px).rgb * 0.25;
  float2 e = min(uv, 1 - uv) * float2(1, px.x / px.y) / 0.09; O.write(float4(c * smoothstep(0.0, 1.0, e.x) * smoothstep(0.0, 1.0, e.y), 1), g); }
kernel void downsample(texture2d<float> I [[texture(0)]], texture2d<float, access::write> O [[texture(1)]], uint2 g [[thread_position_in_grid]]) {
  float2 px = 1.0 / float2(I.get_width(), I.get_height()), uv = (float2(g) + 0.5) / float2(O.get_width(), O.get_height()); float3 c = I.sample(lin, uv).rgb * 0.25;
  for (int k = 0; k < 4; k++) { float2 o = float2(k & 1, k >> 1) * 2 - 1; c += I.sample(lin, uv + o * px).rgb * 0.125; c += I.sample(lin, uv + (k < 2 ? float2(k * 4 - 2, 0) : float2(0, k * 4 - 10)) * px).rgb * 0.0625; }
  O.write(float4(c, 1), g); }
kernel void upsample(texture2d<float> Lo [[texture(0)]], texture2d<float> Hi [[texture(1)]], texture2d<float, access::write> O [[texture(2)]], uint2 g [[thread_position_in_grid]]) {
  float2 px = 1.0 / float2(Lo.get_width(), Lo.get_height()), uv = (float2(g) + 0.5) / float2(O.get_width(), O.get_height()); float3 c = 0; float w = 0;
  for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { float k = (2 - abs(x)) * (2 - abs(y)); c += k * Lo.sample(lin, uv + float2(x, y) * px).rgb; w += k; }
  O.write(float4(mix(Hi.read(g).rgb, c / w, 0.62), 1), g); }

static float3 oetf(float3 c) { return select(1.055 * pow(max(c, 1e-6), 1 / 2.4) - 0.055, c * 12.92, c < 0.0031308); }
kernel void grade(texture2d<float> I [[texture(0)]], texture2d<float> B [[texture(1)]], texture2d<float, access::write> O [[texture(2)]], texture2d<float> St [[texture(3)]], constant U& u [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
  float2 uv = (float2(g) + 0.5) / float2(u.dims.xy); float3 c = I.read(g).rgb * u.tone.rgb;
  float2 q = (uv - 0.5) * 2 * u.lens.xy; float cs = 1 / (1 + dot(q, q)); c *= mix(1.0, cs, u.lens.w) * u.lens.z;
  const float3 LUM = float3(0.229, 0.692, 0.079); float l = dot(c, LUM), k = u.look.y;
  float t = max(l - u.look.x, 0.0) + 0.12 * min(l, u.look.x); t = asinh(t * k) / asinh(k); t = pow(t, u.tone.w);   // the stretch astrophotographers use: lifts faint light, holds highlights
  c = l > 1e-7 ? c / l : float3(1); c = max(mix(float3(1), c, u.look.z), 0.0) * t;
  float3 s = St.read(g).rgb + B.sample(lin, uv).rgb * u.sky.w; c += s * u.lens.z * mix(1.0, cs, u.lens.w);
  c = c / pow(1 + pow(c, 2.6), 1 / 2.6);                       // soft shoulder into white
  O.write(float4(oetf(saturate(c)), 1), g); }
kernel void to_yuv(texture2d<float> I [[texture(0)]], texture2d<float, access::write> Y [[texture(1)]], texture2d<float, access::write> C [[texture(2)]], uint2 g [[thread_position_in_grid]]) {
  int W = I.get_width(), H = I.get_height(); for (uint k = 0; k < 4; k++) { uint2 q = g * 2 + uint2(k & 1, k >> 1); float y = dot(I.read(q).rgb, float3(0.2126, 0.7152, 0.0722)), d = h2(int2(q), 5) + h2(int2(q), 6) - 1; Y.write(float4(floor(64 + 876 * y + d * 0.55 + 0.5) * 64 / 65535.0), q); }
  float3 c = 0; float w = 0; for (int y = 0; y < 2; y++) for (int x = -1; x <= 1; x++) { int2 q = clamp(int2(g * 2) + int2(x, y), int2(0), int2(W - 1, H - 1)); float k = x == 0 ? 2 : 1; c += k * I.read(uint2(q)).rgb; w += k; } c /= w;
  float y = dot(c, float3(0.2126, 0.7152, 0.0722)), cb = (c.b - y) / 1.8556, cr = (c.r - y) / 1.5748; C.write(float4(floor(512 + 896 * cb + (h2(int2(g), 7) - 0.5) * 0.8 + 0.5) * 64 / 65535.0, floor(512 + 896 * cr + (h2(int2(g), 8) - 0.5) * 0.8 + 0.5) * 64 / 65535.0, 0, 0), g); }
