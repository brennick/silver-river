// A model of the Milky Way, seen from the Sun. Lengths are in parsecs. The Sun is the origin, x points at the galactic centre, z at the north pole.
#include <metal_stdlib>
using namespace metal;

// ---- starlight and the smooth part of the dust. The numbers in m come from light.txt
struct Light { uint w, h, steps, pad; float m[29]; };
enum { DISC, LENGTH, HEIGHT, THICK, YOUNG, YHEIGHT, ARM, SPUR, BAR, BARX, BARY, BARZ, ANGLE, CORE, HALO, DUST, DLENGTH, DHEIGHT, DARM, EXTR, EXTB, WARMR, WARMB, BARR, BARB, SKYGLOW, HOLE, SUNZ, CUT };
constant float R0 = 8200;
static float sech2(float x) { float c = cosh(min(abs(x), 20.0)); return 1 / (c * c); }
static float slab(float b) { return clamp(95 / max(abs(sin(b)), 0.07), 140.0, 1300.0); }   // how far away the nearest big dust clouds are at each latitude
static void march(float3 d, constant Light& u, thread float3& fg, thread float3& bg) {
  constant float* m = u.m; fg = 0; bg = 0; float3 T = 1; const float3 EXT = float3(m[EXTR], 1, m[EXTB]); float s = 20, r = pow(26000.0 / 20, 1.0 / u.steps), near = slab(asin(clamp(d.z, -1.0, 1.0)));
  const float pitch = 0.2182, tp = tan(pitch), ca = cos(m[ANGLE]), sa = sin(m[ANGLE]);
  for (uint i = 0; i < u.steps; i++, s *= r) { float ds = s * (r - 1), t = s + 0.5 * ds; float3 p = d * t; float2 g = float2(R0 - p.x, p.y); float R = length(g), z = p.z + m[SUNZ], th = atan2(g.y, g.x);
    float psi = 4 * (th + log(max(R, 100.0) / 9900) / tp); psi -= 2 * M_PI_F * round(psi / (2 * M_PI_F)); float a = psi / 4 * R * sin(pitch), w = smoothstep(2800.0, 4500.0, R) * smoothstep(17000.0, 12000.0, R), arm = exp(-a * a / (2 * 420.0 * 420));   // four trailing arms, and the spur the Sun sits in
    float sp = R - 8350 * exp(-th * tp), spur = exp(-sp * sp / (2 * 330.0 * 330)) * smoothstep(-0.52, -0.3, th) * smoothstep(0.42, 0.2, th);
    float old = exp(-(R - R0) / m[LENGTH]) * (1 - exp(-pow(R / m[HOLE], 3))) * (sech2(z / m[HEIGHT]) + m[THICK] * exp(-abs(z) / 800)), young = m[YOUNG] * exp(-(R - R0) / 3200) * w * sech2(z / m[YHEIGHT]) * (0.12 + m[ARM] * arm + m[SPUR] * spur);
    float bx = (g.x * ca - g.y * sa) / m[BARX], by = (g.x * sa + g.y * ca) / m[BARY], q = pow(pow(bx * bx + by * by, 2) + pow(abs(z) / m[BARZ], 4), 0.25), bar = m[BAR] * (exp(-0.5 * q * q) + m[CORE] * exp(-2.2 * q));
    float3 j = 1e-6 * (m[DISC] * (old * float3(m[WARMR], 1, m[WARMB]) + young * float3(0.90, 1, 1.12)) + bar * float3(m[BARR], 1, m[BARB]) + m[HALO] * pow(1 + (dot(g, g) + 2 * z * z) / 1e7, -1.5)) * (t / (t + m[CUT]));   // the bright nearby stars aren't part of this light: they are drawn one by one
    float ad = a + 150, k = m[DUST] * 1e-3 * exp(-(R - R0) / m[DLENGTH]) * mix(0.25, 1.0, smoothstep(1500.0, 4200.0, R)) * smoothstep(16000.0, 11000.0, R) * sech2(z / (m[DHEIGHT] * (1 + 0.6 * smoothstep(8500.0, 15000.0, R)))) * (1 + m[DARM] * w * exp(-ad * ad / (2 * 330.0 * 330)));
    float3 tau = 0.921 * k * ds * EXT, e = exp(-tau), L = T * j * ds * (1 - e) / max(tau, 1e-6); float f = saturate((near - t) / (0.3 * near) + 0.5); fg += L * f; bg += L * (1 - f); T *= e; }
  bg += T * 1e-3 * m[SKYGLOW]; }
static float3 direction(float2 g, float2 size) { float l = (0.5 - g.x / size.x) * 2 * M_PI_F, b = (0.5 - g.y / size.y) * M_PI_F; return float3(cos(b) * cos(l), cos(b) * sin(l), sin(b)); }
kernel void light(device float4* out [[buffer(0)]], constant Light& u [[buffer(1)]], uint2 g [[thread_position_in_grid]]) { float3 a, b; march(direction(float2(g) + 0.5, float2(u.w, u.h)), u, a, b); out[(g.y * u.w + g.x) * 2] = float4(a, 1); out[(g.y * u.w + g.x) * 2 + 1] = float4(b, 1); }

// ---- soft elliptical shapes, drawn from the lists of numbers in dust.txt and the nebula files
struct Shape { float l, b, s1, s2, angle, a, b2, c; };   // degrees
struct Sheet { float w, h, top, bottom; float gain, grow, wrap, pad; };   // size in pixels, latitude range covered
struct SO { float4 pos [[position]]; float2 p; float3 col [[flat]]; };
vertex SO shape_v(uint i [[vertex_id]], uint k [[instance_id]], const device Shape* sh [[buffer(0)]], constant Sheet& u [[buffer(1)]]) {
  Shape s = sh[k / 2]; SO o; float2 c = float2(i & 1 ? 1 : -1, i & 2 ? 1 : -1) * 3.1; o.p = c; o.col = float3(s.a, s.b2, s.c) * u.gain; float cs = cos(s.angle * M_PI_F / 180), sn = sin(s.angle * M_PI_F / 180); float2 d = float2(c.x * s.s1, c.y * s.s2); d = float2(d.x * cs - d.y * sn, d.x * sn + d.y * cs);   // x to the right, y down, as fitted
  float x = (180 - s.l) + d.x / max(0.2, cos(s.b * M_PI_F / 180)), y = (u.top - s.b) + d.y; if (k & 1) x += s.l > 0 ? 360 : -360;   // once more on the other side of the seam
  o.pos = float4(x / 180 - 1, 1 - 2 * y / (u.top - u.bottom), 0, 1); return o; }
fragment float4 shape_f(SO v [[stage_in]]) { float r = dot(v.p, v.p); return float4(v.col * max(exp(-0.5 * r) - 0.00819, 0.0), 0); }

// ---- fine structure
static uint hsh(int3 p, uint s) { uint n = uint(p.x) * 0x9E3779B1u ^ uint(p.y) * 0x85EBCA77u ^ uint(p.z) * 0xC2B2AE3Du ^ s * 0x27D4EB2Fu; n ^= n >> 15; n *= 0x2C1B3C6Du; n ^= n >> 13; n *= 0x297A2D39u; return n ^ (n >> 16); }
static float rnd(int3 p, uint s) { return float(hsh(p, s)) * 2.3283064e-10; }
static float grad(int3 i, float3 f, uint s) { uint h = hsh(i, s); return dot(float3(h & 1023, (h >> 10) & 1023, (h >> 20) & 1023) * (1 / 511.5) - 1, f); }
static float noise(float3 p, uint s) { float3 b = floor(p), f = p - b; int3 i = int3(b); float3 u = f * f * f * (f * (f * 6 - 15) + 10);   // smooth gradient noise, about -0.8 to 0.8, spread 0.27
  float4 x = mix(float4(grad(i, f, s), grad(i + int3(0, 1, 0), f - float3(0, 1, 0), s), grad(i + int3(0, 0, 1), f - float3(0, 0, 1), s), grad(i + int3(0, 1, 1), f - float3(0, 1, 1), s)),
                 float4(grad(i + int3(1, 0, 0), f - float3(1, 0, 0), s), grad(i + int3(1, 1, 0), f - float3(1, 1, 0), s), grad(i + int3(1, 0, 1), f - float3(1, 0, 1), s), grad(i + int3(1, 1, 1), f - 1, s)), u.x);
  float2 y = mix(x.xz, x.yw, u.y); return mix(y.x, y.y, u.z); }
static float3 noise3(float3 p, uint s) { return float3(noise(p, s), noise(p + 31.7, s + 1), noise(p - 17.3, s + 2)); }
constant float3x3 TURN = float3x3(float3(0.00, 0.80, 0.60), float3(-0.80, 0.36, -0.48), float3(-0.60, -0.48, 0.64));
static float turbulence(float3 q, float size, float pix, float fall, float ridge, uint seed) {   // sums noise from `size` degrees down to a pixel; the ridges make threads. Spread about 0.27 for the first octave
  float a = 1, sum = 0; q *= 57.29578 / size; for (int i = 0; i < 12; i++) { float fade = saturate(size / pix * 0.5 - 0.7); if (fade <= 0) break; float g = noise(q, seed + i), h = noise(q + 5.3, seed + i + 20); sum += a * fade * mix(g, (0.21 - abs(g)) * 1.7, ridge); q = TURN * (q + float3(h, -g, 0.6 * (g + h)) * 0.55) * 2.03 + 7.7; size /= 2.03; a *= fall; } return sum; }

struct Sky { uint w, h, x, y; float ax, gain, rough, warp; float fall, ridge, first, grain; float extr, extb, gw, gh; float dtop, dbottom, seed, pad; };
constexpr sampler wrap(coord::normalized, s_address::repeat, t_address::clamp_to_edge, filter::linear);
static float4 cubic(texture2d<float> t, float2 uv) { float2 sz = float2(t.get_width(), t.get_height()), p = uv * sz - 0.5, i = floor(p), f = p - i; float2 w0 = (1 - f) * (1 - f) * (1 - f) / 6, w1 = (4 - 6 * f * f + 3 * f * f * f) / 6, w3 = f * f * f / 6, w2 = 1 - w0 - w1 - w3, g0 = w0 + w1, g1 = w2 + w3, h0 = (i - 0.5 + w1 / g0) / sz, h1 = (i + 1.5 + w3 / g1) / sz;
  return g0.y * (g0.x * t.sample(wrap, float2(h0.x, h0.y) + 0 / sz) + g1.x * t.sample(wrap, float2(h1.x, h0.y))) + g1.y * (g0.x * t.sample(wrap, float2(h0.x, h1.y)) + g1.x * t.sample(wrap, float2(h1.x, h1.y))); }
static float2 lonlat(float3 d) { return float2(0.5 - atan2(d.y, d.x) / (2 * M_PI_F), asin(clamp(d.z, -1.0, 1.0)) * 180 / M_PI_F); }
static uint e5(float3 c) { c = max(c, 0.0); float m = max(max(c.r, c.g), max(c.b, 1e-8)); int e = max(-16, int(floor(log2(m)))) + 1; float d = exp2(float(e - 9)); if (floor(m / d + 0.5) == 512) { d *= 2; e++; } uint3 v = uint3(c / d + 0.5); return v.b << 18 | v.g << 9 | v.r | uint(e + 15) << 27; }

// Stars too faint to draw one by one: their light arrives in specks, not evenly.
// Each step halves their brightness. SHARE is how much of the light each step carries, as measured in Gaia's map; in brighter, more distant star clouds less of it is in the bright ones.
static float3 specks(int2 g, float3 c, float one, float grain, uint sd) { float I = max(dot(c, float3(0.229, 0.692, 0.079)), 1e-9), fewer = grain * min(1.15, pow(I / 5e-4, -0.15)), got = 0; float3 sum = 0; const float SHARE[8] = {0.05, 0.08, 0.10, 0.08, 0.05, 0.03, 0.02, 0.01};
  for (int k = 0; k < 8; k++, one *= 0.5) { float share = SHARE[k] * fewer, lam = I * share / one; got += share; if (lam > 30) { sum += c * share; continue; } float x = rnd(int3(g, k), sd + 90), p = exp(-lam), acc = p; int m = 0; while (x > acc && m < 60) { m++; p *= lam / m; acc += p; }   // how many fall in this pixel, by chance
    if (m > 0) { float t = (rnd(int3(g, k), sd + 95) + rnd(int3(g, k), sd + 96) - 1) * 0.85; float3 h = c / I * exp(float3(0.42, 0, -0.62) * t); h /= dot(h, float3(0.229, 0.692, 0.079)); sum += h * one * m * (0.7 + 0.6 * rnd(int3(g, k), sd + 97)); } }
  return c * max(0.0, 1 - got) + sum; }

kernel void sky(device uint* out [[buffer(0)]], constant Sky& u [[buffer(1)]], texture2d<float> FG [[texture(0)]], texture2d<float> BG [[texture(1)]], texture2d<float> DU [[texture(2)]], texture2d<float> TI [[texture(3)]], texture2d<float> GL [[texture(4)]], uint2 t [[thread_position_in_grid]]) {
  uint2 g = t + uint2(u.x, u.y); float2 size = float2(u.w, u.h); float3 d = direction(float2(g) + 0.5, size); float pix = 360 / size.x; uint sd = uint(u.seed);
  // Bend the measured shapes a little, so their soft edges break into tongues and wisps.
  float3 q = d * 57.29578; float3 w = 0.55 * noise3(q / 1.3, sd + 40) + 0.24 * noise3(q / 0.45, sd + 43) + 0.10 * noise3(q / 0.16, sd + 46) + 0.045 * noise3(q / 0.06, sd + 49); float3 dw = normalize(d + w * u.warp / 57.29578);
  float2 a = lonlat(dw); float A = cubic(DU, float2(a.x, (u.dtop - a.y) / (u.dtop - u.dbottom))).x; if (a.y > u.dtop || a.y < u.dbottom) A = 0;
  float n = turbulence(dw, u.first, pix, u.fall, u.ridge, sd); A = u.gain * (A + (min(max(A, 0.0), 0.7 + 0.35 * A) + 0.22 * exp(-a.y * a.y / 120)) * (exp(u.rough * n - 0.045 * u.rough * u.rough) - 1));
  float2 uv = (float2(g) + 0.5) / size; float3 fg = FG.sample(wrap, uv).rgb, bg = BG.sample(wrap, uv).rgb, c = fg + bg * exp(-0.921 * A * float3(u.extr, 1, u.extb));
  float3 m = TI.sample(wrap, float2(uv.x, (u.dtop - lonlat(d).y) / (u.dtop - u.dbottom))).rgb; float l0 = dot(c, float3(0.229, 0.692, 0.079)); c *= exp(float3(m.y, 0, m.z)); c *= l0 * exp(m.x) / max(dot(c, float3(0.229, 0.692, 0.079)), 1e-9);   // measured colour of the star clouds
  c += 1.05e-4 * float3(1.05, 1, 0.95);   // light of the scattered stars the shapes were measured without
  if (u.grain > 0) { int2 at = int2(g); int W = int(u.w); float one = 1.9e-2 * pow(size.x / 32768, 2) / max(0.2, sqrt(1 - d.z * d.z)); float3 a = specks(at, c, one, u.grain, sd) * 0.8; const int2 N[4] = {int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1)};   // each star spills a little into the pixels around it, which keeps it from flickering as it moves
    for (int k = 0; k < 4; k++) { int2 q2 = at + N[k]; q2.x = (q2.x + W) % W; a += specks(q2, c, one, u.grain, sd) * 0.05; } c = a; }
  // Dust lit by the bright stars inside it, and the Andromeda galaxy.
  float2 gl = lonlat(normalize(d + w * 0.05 / 57.29578)); float3 lit = cubic(GL, float2(gl.x, (u.dtop - gl.y) / (u.dtop - u.dbottom))).rgb; if (max(lit.r, max(lit.g, lit.b)) > 0.004) { float k = turbulence(d, 0.16, pix, 0.7, 0.35, sd + 200); lit = max(lit, 0.0); c += lit * lit * 1e-3 * exp(0.55 * k); }
  out[g.y * u.w + g.x] = e5(c); }

// Glowing hydrogen (red) and oxygen (teal). The measured shapes are on a log scale; threads and ripples are added where the gas is bright.
kernel void gas(device half2* out [[buffer(0)]], constant Sky& u [[buffer(1)]], texture2d<float> GA [[texture(0)]], uint2 t [[thread_position_in_grid]]) {
  uint2 g = t + uint2(u.x, u.y); float l = (0.5 - (g.x + 0.5) / u.w) * 2 * M_PI_F, b = (0.5 - (g.y + 0.5) / u.h) * M_PI_F / 2; float3 d = float3(cos(b) * cos(l), cos(b) * sin(l), sin(b)); float pix = 360.0 / u.w; uint sd = uint(u.seed) + 300;
  float3 q = d * 57.29578, w = 0.50 * noise3(q / 0.6, sd + 40) + 0.24 * noise3(q / 0.21, sd + 43) + 0.11 * noise3(q / 0.075, sd + 46) + 0.05 * noise3(q / 0.03, sd + 49); float2 a = lonlat(normalize(d + w * u.warp / 57.29578)); float2 v = cubic(GA, float2(a.x, (45 - a.y) / 90)).xy;
  float n = turbulence(normalize(d + w * 0.5 * u.warp / 57.29578), u.first, pix, u.fall, u.ridge, sd), o = turbulence(normalize(d + w * 0.5 * u.warp / 57.29578), u.first * 0.8, pix, u.fall, u.ridge, sd + 60), k = smoothstep(0.1, 1.6, v.x), ko = smoothstep(0.1, 1.4, v.y);
  v += u.rough * float2(n * k, (0.45 * n + 0.75 * o) * ko); v = clamp(v, 0.0, 8.0); out[g.y * u.w + g.x] = half2(3 + 6 * (exp(v.x) - 1), 1 + 3 * (exp(v.y) - 1)); }
