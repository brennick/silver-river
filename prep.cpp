// Turns the downloaded sky data into three layers the renderer reads.
//   ./prep sky     NASA's Gaia map  -> build/sky.rgb9e5   32768 x 16384, galactic coordinates, colours repaired
//   ./prep stars   Gaia + HYG       -> build/stars.bin    direction, distance, colour and brightness of each star
//   ./prep gas     hydrogen surveys -> build/gas.rg16f    32768 x 8192 (|b| < 45), hydrogen and oxygen, in rayleighs
// Every map has galactic longitude 0 in the middle, increasing to the left, and north at the top.
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <unordered_map>
#include <vector>
#include <arm_neon.h>
#include <dirent.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>
#include <zlib.h>
using std::string; using std::vector;
static const double RAD = M_PI / 180;
static int cores() { if (const char* e = getenv("CORES")) return std::max(1, atoi(e)); int n = 1; size_t z = sizeof n; sysctlbyname("hw.ncpu", &n, &z, 0, 0); return std::max(1, n * 4 / 5); }   // leave a fifth of the processor free
static void par(size_t n, void (^f)(size_t)) { std::atomic<size_t> next{0}; auto* nx = &next; dispatch_apply(std::min((size_t)cores(), n), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(size_t) { for (size_t i; (i = (*nx)++) < n;) f(i); }); }
static void die(const string& s) { fprintf(stderr, "%s\n", s.c_str()); exit(1); }
struct Map { const uint8_t* p; size_t n; };
static Map open_map(const string& f) { int fd = open(f.c_str(), O_RDONLY); struct stat s; if (fd < 0 || fstat(fd, &s)) die("can't open " + f); return {(const uint8_t*)mmap(0, s.st_size, PROT_READ, MAP_PRIVATE, fd, 0), (size_t)s.st_size}; }
static void write_all(const string& f, const void* p, size_t n) { FILE* o = fopen(f.c_str(), "wb"); if (!o || fwrite(p, 1, n, o) != n) die("can't write " + f); fclose(o); printf("wrote %s (%.0f MB)\n", f.c_str(), n / 1e6); }
static vector<float> blur(const vector<float>& a, int W, int H, int ch, float sigma) {  // wraps in longitude
  int R = ceilf(sigma * 3); vector<float> k(2 * R + 1), t(a.size()), o(a.size()); float s = 0; for (int i = -R; i <= R; i++) s += k[i + R] = expf(-0.5f * i * i / sigma / sigma); for (auto& x : k) x /= s;
  const float *A = a.data(), *K = k.data(); float *T = t.data(), *O = o.data();
  par(H, ^(size_t y) { for (int x = 0; x < W; x++) for (int c = 0; c < ch; c++) { float v = 0; for (int i = -R; i <= R; i++) v += K[i + R] * A[(y * W + ((x + i) % W + W) % W) * ch + c]; T[(y * W + x) * ch + c] = v; } });
  par(H, ^(size_t y) { for (int x = 0; x < W; x++) for (int c = 0; c < ch; c++) { float v = 0; for (int i = -R; i <= R; i++) v += K[i + R] * T[(std::clamp((int)y + i, 0, H - 1) * W + x) * ch + c]; O[(y * W + x) * ch + c] = v; } });
  return o; }

// ---- sky
static const int EW = 65536, EH = 32768;
struct Exr { Map m; const uint64_t* off; };   // half-float RGB, zip-compressed in blocks of 16 lines
static Exr open_exr(const string& f) { Map m = open_map(f); size_t p = 8; while (m.p[p]) { p += strlen((char*)m.p + p) + 1; p += strlen((char*)m.p + p) + 1; int n; memcpy(&n, m.p + p, 4); p += 4 + n; } return {m, (const uint64_t*)(m.p + p + 1)}; }
static void block(const Exr& e, int b, uint8_t* a, uint8_t* o) { const uint8_t* q = e.m.p + e.off[b]; int sz; memcpy(&sz, q + 4, 4); uLongf n = 16ul * EW * 6; if ((size_t)sz == n) { memcpy(o, q + 8, n); return; }
  if (uncompress(a, &n, q + 8, sz) != Z_OK) die("bad block"); for (size_t i = 1; i < n; i++) a[i] = a[i - 1] + a[i] - 128; size_t h = (n + 1) / 2; for (size_t i = 0; i < h; i++) { o[2 * i] = a[i]; o[2 * i + 1] = a[h + i]; } }
static uint32_t e5(float r, float g, float b) { r = std::max(r, 0.f); g = std::max(g, 0.f); b = std::max(b, 0.f); float m = std::max({r, g, b, 1e-8f}); int e = std::max(-16, (int)floorf(log2f(m))) + 1; float d = exp2f(e - 9); if (floorf(m / d + .5f) == 512) { d *= 2; e++; } return (uint32_t)(b / d + .5f) << 18 | (uint32_t)(g / d + .5f) << 9 | (uint32_t)(r / d + .5f) | (uint32_t)(e + 15) << 27; }
static void d5(uint32_t v, float* c) { float s = exp2f((int)(v >> 27) - 24); c[0] = (v & 511) * s; c[1] = (v >> 9 & 511) * s; c[2] = (v >> 18 & 511) * s; }
// Dust lit by nearby stars, and the Andromeda galaxy: photographs with their stars taken out, faded into the map
struct Cloud { const char* name; double l, b; int w, h; float open, soft, rx, ry, turn, gain, tint[3]; };   // size in tiles; star-removal radius, blur (pixels); fade ellipse (degrees, tilt); brightness
static const Cloud CLOUDS[] = {{"antares", 353.0, 17.0, 5, 5, 5, 2.2, 5.2, 4.2, 20, .034, {.95, .92, 1.08}}, {"pleiades", 166.55, -23.5, 2, 2, 5, 2.5, 1.3, 1.1, 0, .012, {.7, .9, 1.15}}, {"andromeda", 121.17, -21.57, 2, 2, 0, .7, 2.1, .85, 0, .019, {1.0, .95, .95}}};
static void add_clouds(vector<float>* add, int* box, const Cloud& c) { int W = c.w * 256, H = c.h * 256; vector<float> a((size_t)W * H * 3); double PX = 360. / 32768; int cx = (int)lround((180 - (fmod(c.l + 180, 360) - 180)) / PX - c.w * 128), cy = (int)lround((c.b + 45) / PX - c.h * 128);
  for (int x = 0; x < c.w; x++) for (int y = 0; y < c.h; y++) { Map m = open_map("data/clouds/" + string(c.name) + "_" + std::to_string(x) + "_" + std::to_string(y) + ".fits"); size_t p = 0; while (memcmp(m.p + p, "END ", 4)) p += 80; p = (p / 2880 + 1) * 2880; for (int k = 0; k < 3; k++) for (int j = 0; j < 256; j++) for (int i = 0; i < 256; i++) { float v = m.p[p + (k * 256 + j) * 256 + i] / 255.f; a[((size_t)(H - 1 - (y * 256 + j)) * W + x * 256 + i) * 3 + k] = v * v; } }
  int R = c.open; if (R) { vector<float> t = a; auto rank = [&](bool hi) { vector<float> o(a.size()); for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) for (int k = 0; k < 3; k++) { float v = hi ? 0 : 9; for (int j = -R; j <= R; j++) for (int i = -R; i <= R; i++) if (i * i + j * j <= R * R) { float q = t[((size_t)std::clamp(y + j, 0, H - 1) * W + std::clamp(x + i, 0, W - 1)) * 3 + k]; v = hi ? std::max(v, q) : std::min(v, q); } o[((size_t)y * W + x) * 3 + k] = v; } t = o; }; rank(false); rank(true); a = t; }   // opening: anything smaller than the disc disappears
  a = blur(a, W, H, 3, c.soft); float base[3]; for (int k = 0; k < 3; k++) { vector<float> v; for (int i = k; i < W * H * 3; i += 3 * 7) v.push_back(a[i]); std::nth_element(v.begin(), v.begin() + v.size() * (R ? 35 : 25) / 100, v.end()); base[k] = v[v.size() * (R ? 35 : 25) / 100]; }
  float ct = cosf(c.turn * RAD), st = sinf(c.turn * RAD); for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) { float u = (W * .5f - x) * PX, v = (H * .5f - y) * PX, p = (u * ct + v * st) / c.rx, q = (-u * st + v * ct) / c.ry, f = std::clamp(1.3f - sqrtf(p * p + q * q), 0.f, .9f) / .9f; f = f * f * (3 - 2 * f); for (int k = 0; k < 3; k++) { float& z = a[((size_t)y * W + x) * 3 + k]; z = std::max(z - base[k], 0.f) * f * c.gain * c.tint[k]; } }
  *add = a; box[0] = cx; box[1] = 16384 - 4096 - cy - H; box[2] = W; box[3] = H; }
static void sky() {
  Exr e = open_exr("data/milkyway/milkyway_2020_64k_gal.exr"); const int LW = 1024, LH = 512, S = EW / LW, W = EW / 2, H = EH / 2; vector<float> lo(LW * LH * 3); float* L = lo.data(); const Exr* E = &e;
  par(EH / 16, ^(size_t b) { vector<uint8_t> a(16ul * EW * 6), o(a.size()); block(*E, b, a.data(), o.data()); const float16_t* s = (const float16_t*)o.data(); int y = b * 16 / S; static dispatch_queue_t q = dispatch_queue_create("sum", 0); vector<float> t(LW * 3);
    for (int r = 0; r < 16; r++) for (int c = 0; c < 3; c++) { const float16_t* p = s + ((size_t)r * 3 + 2 - c) * EW; for (int x = 0; x < EW; x++) t[x / S * 3 + c] += std::min((float)p[x], 0.25f); } float* T = t.data();
    dispatch_sync(q, ^{ for (int i = 0; i < LW * 3; i++) L[y * LW * 3 + i] += T[i] / (S * S); }); });
  // A quarter of Gaia's stars have no measured colour and the map draws them white, which greys the dustiest lanes. Carry the colour of the brighter sky around them inwards.
  vector<float> wide = blur(lo, LW, LH, 3, 9), near = blur(lo, LW, LH, 3, 1.2); const float *Wd = wide.data(), *Nr = near.data();
  const int NC = 3; vector<vector<float>> cl(NC); vector<int> bx(NC * 4); for (int i = 0; i < NC; i++) add_clouds(&cl[i], &bx[i * 4], CLOUDS[i]); const vector<float>* CL = cl.data(); const int* BX = bx.data();
  uint32_t* out = (uint32_t*)malloc((size_t)W * H * 4);
  par(EH / 16, ^(size_t b) { vector<uint8_t> a(16ul * EW * 6), o(a.size()); block(*E, b, a.data(), o.data()); const float16_t* s = (const float16_t*)o.data();
    for (int r = 0; r < 8; r++) { int y = b * 8 + r; float v = (y + .5f) / H * LH - .5f; int y0 = std::clamp((int)floorf(v), 0, LH - 2); float fy = std::clamp(v - y0, 0.f, 1.f);
      for (int x = 0; x < W; x++) { float c[3]; for (int k = 0; k < 3; k++) { const float16_t* p = s + ((size_t)(2 * r) * 3 + 2 - k) * EW + 2 * x; const float16_t* q = p + 3ul * EW; c[k] = .25f * ((float)p[0] + p[1] + q[0] + q[1]); }
        float u = (x + .5f) / W * LW - .5f; int x0 = (int)floorf(u); float fx = u - x0; int xa = (x0 + LW) % LW, xb = (x0 + 1) % LW; float w[3], n[3];
        for (int k = 0; k < 3; k++) { auto g = [&](const float* A) { return (A[(y0 * LW + xa) * 3 + k] * (1 - fx) + A[(y0 * LW + xb) * 3 + k] * fx) * (1 - fy) + (A[((y0 + 1) * LW + xa) * 3 + k] * (1 - fx) + A[((y0 + 1) * LW + xb) * 3 + k] * fx) * fy; }; w[k] = g(Wd); n[k] = g(Nr); }
        float lw = .25f * w[0] + .6f * w[1] + .15f * w[2], ln = .25f * n[0] + .6f * n[1] + .15f * n[2], dark = std::clamp(1 - ln / lw, 0.f, 1.f), red = powf(1 + dark, .28f);   // dust: dimmer than its surroundings, and redder
        float m[3], t = 0; for (int k = 0; k < 3; k++) { float cw = w[k] / lw, cn = n[k] / ln; if (k == 0) cw *= red; if (k == 2) cw /= red * red; float target = cn * .35f + cw * .65f; m[k] = target / cn; }
        float l0 = .25f * c[0] + .6f * c[1] + .15f * c[2]; for (int k = 0; k < 3; k++) c[k] *= m[k]; t = .25f * c[0] + .6f * c[1] + .15f * c[2]; float g = t > 0 ? l0 / t : 1; for (int k = 0; k < 3; k++) c[k] *= g; for (int i = 0; i < NC; i++) { int xx = x - BX[4 * i], yy = y - BX[4 * i + 1]; if (xx >= 0 && yy >= 0 && xx < BX[4 * i + 2] && yy < BX[4 * i + 3]) for (int k = 0; k < 3; k++) c[k] += CL[i][((size_t)yy * BX[4 * i + 2] + xx) * 3 + k]; } out[(size_t)y * W + x] = e5(c[0], c[1], c[2]); } } });
  // Calm the faintest stars, which otherwise read as film grain: keep the dust and the glow, shrink what stands out from the pixels around it.
  uint32_t* fin = (uint32_t*)malloc((size_t)W * H * 4); const float keep = getenv("KEEP") ? atof(getenv("KEEP")) : 0.4f; const int R = 2, B = 64;
  par(H / B, ^(size_t b) { const int w2 = W + 2 * R, h2 = B + 2 * R; vector<float> px((size_t)w2 * h2 * 3), lm((size_t)w2 * h2); for (int j = 0; j < h2; j++) { int y = std::clamp((int)b * B + j - R, 0, H - 1); for (int i = 0; i < w2; i++) { float* c = &px[((size_t)j * w2 + i) * 3]; d5(out[(size_t)y * W + ((i - R) & (W - 1))], c); lm[(size_t)j * w2 + i] = .25f * c[0] + .6f * c[1] + .15f * c[2]; } }
    for (int j = 0; j < B; j++) for (int i = 0; i < W; i++) { float v[25], m[3] = {0, 0, 0}, sum = 0; int n = 0; for (int q = 0; q <= 2 * R; q++) for (int r = 0; r <= 2 * R; r++) { size_t k = (size_t)(j + q) * w2 + i + r; v[n++] = lm[k]; sum += lm[k]; for (int c = 0; c < 3; c++) m[c] += px[k * 3 + c]; }
      size_t k = (size_t)(j + R) * w2 + i + R; float l = lm[k]; std::nth_element(v, v + 12, v + 25); float base = .5f * v[12] + .5f * sum / 25, o = base + keep * (l - base), z[3]; for (int c = 0; c < 3; c++) z[c] = o * (.6f * m[c] / std::max(sum, 1e-9f) + .4f * px[k * 3 + c] / std::max(l, 1e-9f)); fin[((size_t)b * B + j) * W + i] = e5(z[0], z[1], z[2]); } });
  write_all("build/sky.rgb9e5", fin, (size_t)W * H * 4); }

// ---- stars
struct Star { float x, y, z, d, r, g, b, mag; };   // unit direction (galactic), distance in light years, colour of brightness 1, visual magnitude
static void galactic(double ra, double de, float* o) { ra *= RAD; de *= RAD; double x = cos(de) * cos(ra), y = cos(de) * sin(ra), z = sin(de);
  o[0] = -0.0548755604 * x - 0.8734370902 * y - 0.4838350155 * z; o[1] = 0.4941094279 * x - 0.4448296300 * y + 0.7469822445 * z; o[2] = -0.8676661490 * x - 0.1980763734 * y + 0.4559837762 * z; }
static void tint(double T, Star& s) { T = std::clamp(T, 2400., 30000.);   // colour of a glowing body, in linear Display P3
  double x = T < 4000 ? -0.2661239e9 / T / T / T - 0.2343589e6 / T / T + 0.8776956e3 / T + 0.179910 : -3.0258469e9 / T / T / T + 2.1070379e6 / T / T + 0.2226347e3 / T + 0.240390, y = T < 2222 ? 0 : T < 4000 ? -0.9549476 * x * x * x - 1.37418593 * x * x + 2.09137015 * x - 0.16748867 : 3.0817580 * x * x * x - 5.87338670 * x * x + 3.75112997 * x - 0.37001483;
  double X = x / y, Z = (1 - x - y) / y, r = 2.4934969 * X - 0.9313836 - 0.4027108 * Z, g = -0.8294890 * X + 1.7626641 + 0.0236247 * Z, b = 0.0358458 * X - 0.0761724 + 0.9568845 * Z, l = .229 * r + .692 * g + .079 * b; s.r = std::max(0., r / l); s.g = std::max(0., g / l); s.b = std::max(0., b / l); }
static double teff(double bv) { bv = std::clamp(bv, -0.32, 2.4); return 4600 * (1 / (0.92 * bv + 1.7) + 1 / (0.92 * bv + 0.62)); }
static vector<string> split(const string& s) { vector<string> v(1); bool q = false; for (char c : s) { if (c == '"') q = !q; else if (c == ',' && !q) v.emplace_back(); else v.back() += c; } return v; }
static void stars() { vector<Star> out; std::unordered_multimap<int, std::pair<double, double>> seen; auto cell = [](double ra, double de) { return (int)(floor((de + 90) * 20)) * 100000 + (int)floor(ra * 20); };
  FILE* f = fopen("data/hyg/hygdata_v41.csv", "r"); if (!f) die("no HYG data"); char* ln = 0; size_t cap = 0; getline(&ln, &cap, f); auto h = split(ln); auto col = [&](const char* n) { return (int)(std::find(h.begin(), h.end(), n) - h.begin()); };
  int cr = col("ra"), cd = col("dec"), cs = col("dist"), cm = col("mag"), cc = col("ci"), cb = col("bayer"), ck = col("con"), ch = col("hip"), cp = col("proper"); FILE* names = fopen("build/names.txt", "w");
  while (getline(&ln, &cap, f) > 0) { auto v = split(ln); double m = atof(v[cm].c_str()); if (m > 8 || m < -5) continue; double ra = atof(v[cr].c_str()) * 15, de = atof(v[cd].c_str()), d = atof(v[cs].c_str()); Star s; galactic(ra, de, &s.x); s.d = d > 0 && d < 90000 ? d * 3.26156 : 3000; tint(teff(v[cc].empty() ? 0.4 : atof(v[cc].c_str())), s); s.mag = m;
    if (!v[cb].empty() && m < 6.5) fprintf(names, "%s %s %zu %.2f %s\n", v[ck].c_str(), v[cb].c_str(), out.size(), m, v[cp].c_str()); seen.emplace(cell(ra, de), std::pair{ra, de}); out.push_back(s); }
  fclose(f); fclose(names); size_t bright = out.size(), dup = 0, far = 0; DIR* dir = opendir("data/gaia/parts"); if (!dir) die("no Gaia data"); vector<string> files; while (auto* e = readdir(dir)) if (strstr(e->d_name, ".csv") && !strstr(e->d_name, ".part")) files.push_back(e->d_name); std::sort(files.begin(), files.end());
  for (auto& n : files) { f = fopen(("data/gaia/parts/" + n).c_str(), "r"); while (getline(&ln, &cap, f) > 10) { char* p = ln; double a[6]; bool has[6]; for (int i = 0; i < 6; i++) { char* e; a[i] = strtod(p, &e); has[i] = e != p; p = strchr(p, ','); if (p) p++; else if (i < 5) { has[5] = false; break; } }
      double x = has[5] ? a[5] : 0.8, V = a[4] + 0.0257 + 0.0924 * x + 0.1623 * x * x - 0.009 * x * x * x; if (V < 5) continue; if (V < 9) { bool hit = false; double k = cos(a[1] * RAD); for (int i = -1; i <= 1 && !hit; i++) for (int j = -1; j <= 1 && !hit; j++) { auto q = seen.equal_range(cell(a[0] + j * .05, a[1] + i * .05)); for (auto t = q.first; t != q.second; ++t) if (hypot((t->second.first - a[0]) * k, t->second.second - a[1]) < 0.012) hit = true; } if (hit) { dup++; continue; } }
      Star s; galactic(a[0], a[1], &s.x); if (has[2] && has[3] && a[2] > 4 * a[3]) s.d = 3261.56 / a[2]; else { s.d = 6500; far++; } tint(teff(0.02 + 0.80 * x), s); s.mag = V; out.push_back(s); } fclose(f); }
  std::stable_sort(out.begin() + bright, out.end(), [](const Star& a, const Star& b) { return a.mag < b.mag; });
  printf("%zu bright stars from HYG, %zu more from Gaia (%zu already in HYG, %zu without a good distance), %zu patches\n", bright, out.size() - bright, dup, far, files.size()); write_all("build/stars.bin", out.data(), out.size() * sizeof(Star)); }

// ---- gas
static const int GW = 32768, GH = 8192, TS = 1024;
static vector<float> tiles(const string& d) { vector<float> o((size_t)GW * GH, NAN); float* O = o.data(); const string* D = &d; par(GW / TS * GH / TS, ^(size_t k) { int i = k / 8, j = k % 8; char n[64]; snprintf(n, 64, "/%02d_%d.fits", i, j); string p = "data/" + *D + n; if (access(p.c_str(), R_OK)) return; Map m = open_map(p); size_t a = 0; while (a < m.n && memcmp(m.p + a, "END ", 4)) a += 80; bool whole = false; for (size_t i = 0; i < a; i += 80) if (!memcmp(m.p + i, "BITPIX  =", 9)) whole = atoi((const char*)m.p + i + 9) == 32; a = (a / 2880 + 1) * 2880; const uint32_t* q = (const uint32_t*)(m.p + a);  // SHASSA is stored as whole numbers, the others as decimals
    for (int y = 0; y < TS; y++) for (int x = 0; x < TS; x++) { uint32_t u = __builtin_bswap32(q[y * TS + x]); float v; if (whole) v = (int32_t)u < -100000 ? NAN : (float)(int32_t)u; else memcpy(&v, &u, 4); O[(size_t)(GH - 1 - (j * TS + y)) * GW + i * TS + x] = v; } munmap((void*)m.p, m.n); }); return o; }
static vector<float> shrink(const vector<float>& a, int S) { int w = GW / S, h = GH / S; vector<float> o((size_t)w * h); float* O = o.data(); const float* A = a.data(); par(h, ^(size_t y) { for (int x = 0; x < w; x++) { float s = 0; int n = 0; for (int j = 0; j < S; j++) for (int i = 0; i < S; i++) { float v = A[(y * S + j) * GW + x * S + i]; if (v == v) { s += v; n++; } } O[y * w + x] = n > S * S / 2 ? s / n : NAN; } }); return o; }
static void gas() { printf("reading\n"); vector<float> n = tiles("nsns"), s = tiles("shassa"), f = tiles("finkbeiner"); float *N = n.data(), *S = s.data(), *F = f.data();
  vector<float> c = s; float* C = c.data();   // SHASSA has the leftovers of badly subtracted stars: replace anything that stands out from its neighbourhood
  par(GH, ^(size_t y) { vector<float> w; for (int x = 0; x < GW; x++) { float v = S[y * GW + x]; if (v != v) continue; w.clear(); for (int j = -8; j <= 8; j += 2) for (int i = -8; i <= 8; i += 2) { int yy = (int)y + j; if (yy < 0 || yy >= GH) continue; float q = S[(size_t)yy * GW + ((x + i) & (GW - 1))]; if (q == q) w.push_back(q); } if (w.size() < 20) continue;
      auto med = [&] { std::nth_element(w.begin(), w.begin() + w.size() / 2, w.end()); return w[w.size() / 2]; }; float m = med(); for (auto& q : w) q = fabsf(q - m); float dev = med() + 4 + .02f * fabsf(m); float t = std::clamp((fabsf(v - m) / dev - 2.2f) / 1.5f, 0.f, 1.f); C[y * GW + x] = v + (m - v) * t; } });
  // Bright stars also bled in long streaks across its camera. Wherever it strays too far from Finkbeiner's star-free map, use that map instead.
  { auto a0 = shrink(c, 32), g0 = shrink(f, 32); double p = 0, q = 0; for (size_t i = 0; i < a0.size(); i++) if (a0[i] == a0[i] && g0[i] > 20 && g0[i] < 300) { p += a0[i]; q += g0[i]; } const float k = q / p; vector<float> d(a0.size()); for (size_t i = 0; i < d.size(); i++) d[i] = a0[i] == a0[i] && g0[i] == g0[i] ? std::clamp(g0[i] - a0[i] * k, -10 - .3f * g0[i], 10 + .3f * g0[i]) : 0; d = blur(d, GW / 32, GH / 32, 1, 2.5); const float* DD = d.data();
    vector<uint8_t> bad((size_t)GW * GH), wide((size_t)GW * GH); uint8_t *B = bad.data(), *Wd = wide.data(); size_t* cnt = (size_t*)calloc(GH, sizeof(size_t));
    par(GH, ^(size_t y) { for (int x = 0; x < GW; x++) { size_t i = y * GW + x; if (C[i] != C[i] || F[i] != F[i]) continue; float v = C[i] * k + DD[y / 32 * (GW / 32) + x / 32], dev = fabsf(v - F[i]) / (4 + .55f * fabsf(F[i])); B[i] = 255 * std::clamp((dev - .7f) / .6f, 0.f, 1.f); } });
    par(GH, ^(size_t y) { for (int x = 0; x < GW; x++) { int m = 0; for (int j = -5; j <= 5; j++) for (int i = -5; i <= 5; i++) if (i * i + j * j <= 25) m = std::max(m, (int)B[(size_t)std::clamp((int)y + j, 0, GH - 1) * GW + ((x + i) & (GW - 1))]); Wd[y * GW + x] = m; cnt[y] += m > 127; } });
    par(GH, ^(size_t y) { for (int x = 0; x < GW; x++) { size_t i = y * GW + x; if (C[i] != C[i] || F[i] != F[i]) continue; int t = 0; for (int j = -2; j <= 2; j++) for (int q = -2; q <= 2; q++) t += Wd[(size_t)std::clamp((int)y + j, 0, GH - 1) * GW + ((x + q) & (GW - 1))]; float w = t / 6375.f; if (w > 0) C[i] += ((F[i] - DD[y / 32 * (GW / 32) + x / 32]) / k - C[i]) * w; } });
    size_t n = 0; for (int y = 0; y < GH; y++) n += cnt[y]; printf("SHASSA: replaced %.1f%% of the southern map\n", 100. * n / GW / GH); }
  // Join the surveys: both keep their own fine detail but take their overall brightness from Finkbeiner's calibrated map.
  const int Q = 32, w = GW / Q, h = GH / Q; auto a = shrink(n, Q), b = shrink(c, Q), g = shrink(f, Q);
  double sn = 0, sf = 0, ss = 0, sg = 0; for (int i = 0; i < w * h; i++) if (g[i] > 20 && g[i] < 300) { if (a[i] == a[i]) { sn += a[i]; sf += g[i]; } if (b[i] == b[i]) { ss += b[i]; sg += g[i]; } } double kn = sf / sn, ks = sg / ss; printf("scale: NSNS x%.4f, SHASSA x%.4f\n", kn, ks);
  // The correction is limited, or the brightest nebulae would dig dark holes around themselves.
  vector<float> out((size_t)GW * GH); float* O = out.data(); vector<float> dn(w * h), ds(w * h); for (int i = 0; i < w * h; i++) { bool ok = g[i] == g[i]; dn[i] = ok && a[i] == a[i] ? g[i] - a[i] * kn : 0; ds[i] = ok && b[i] == b[i] ? g[i] - b[i] * ks : 0; dn[i] = std::clamp(dn[i], -3 - .15f * g[i], 6 + .3f * g[i]); ds[i] = std::clamp(ds[i], -10 - .3f * g[i], 10 + .3f * g[i]); if (!ok) dn[i] = ds[i] = 0; }
  dn = blur(dn, w, h, 1, 2.5); ds = blur(ds, w, h, 1, 2.5); const float *DN = dn.data(), *DS = ds.data();
  par(GH, ^(size_t y) { float bb = (90.f * (0.5f - (y + .5f) / GH)) * RAD; for (int x = 0; x < GW; x++) { size_t i = y * GW + x; float l = (180 - 360.f * (x + .5f) / GW) * RAD; float z = -0.4838350155f * cosf(bb) * cosf(l) + 0.7469822445f * cosf(bb) * sinf(l) + 0.4559837762f * sinf(bb), de = asinf(std::clamp(z, -1.f, 1.f)) / RAD;
      auto lo = [&](const float* D) { float u = (x + .5f) / Q - .5f, v = (y + .5f) / Q - .5f; int x0 = floorf(u), y0 = std::clamp((int)floorf(v), 0, h - 2); float fx = u - x0, fy = std::clamp(v - y0, 0.f, 1.f); int xa = (x0 + w) % w, xb = (x0 + 1) % w; return (D[y0 * w + xa] * (1 - fx) + D[y0 * w + xb] * fx) * (1 - fy) + (D[(y0 + 1) * w + xa] * (1 - fx) + D[(y0 + 1) * w + xb] * fx) * fy; };
      float vn = N[i] * kn + lo(DN) * .7f, vs = C[i] * ks + lo(DS), t = std::clamp((de + 14) / 8, 0.f, 1.f); t = t * t * (3 - 2 * t); bool on = vn == vn, os = vs == vs; float v = on && os ? vs + (vn - vs) * t : on ? vn : os ? vs : F[i]; O[i] = v == v ? std::max(v, 0.f) : 0; } });
  // What's left of the very brightest southern stars: around each, hold the gas to the range seen in a ring further out.
  { FILE* f = fopen("build/stars.bin", "rb"); if (!f) die("run ./prep stars first"); Star t; int fixed = 0; while (fread(&t, sizeof t, 1, f) == 1 && t.mag < 90) { if (t.mag > 2.6) { if (ftell(f) > 32 * 45000) break; continue; } double de = asin(-0.4838350155 * t.x + 0.7469822445 * t.y + 0.4559837762 * t.z) / RAD, b = asin(t.z) / RAD, l = atan2(t.y, t.x) / RAD, r = 0.7 + 0.25 * std::max(0., 2.0 - t.mag); if (de > -5 || fabs(b) > 42) continue; fixed++; if (t.r > 2 * t.b && fabs(b) < 10) r *= 2.4;   // red giants bled furthest, the survey being taken in red light
      const double px = 360. / GW, cb = cos(b * RAD); int cx = (180 - l) / px, cy = (45 - b) / px, R = 1.9 * r / px, Rx = R / cb; vector<float> ring; auto at = [&](int x, int y) -> float& { return O[(size_t)y * GW + ((x + GW) & (GW - 1))]; };
      for (int y = std::max(0, cy - R); y <= std::min(GH - 1, cy + R); y++) for (int x = cx - Rx; x <= cx + Rx; x += 2) { double d = hypot((x - cx) * cb, y - cy) * px; if (d > 1.35 * r && d < 1.9 * r) ring.push_back(at(x, y)); } if (ring.size() < 50) continue; std::sort(ring.begin(), ring.end()); float lo = ring[ring.size() / 5], hi = ring[ring.size() * 3 / 5];
      for (int y = std::max(0, cy - R); y <= std::min(GH - 1, cy + R); y++) for (int x = cx - Rx; x <= cx + Rx; x++) { double d = hypot((x - cx) * cb, y - cy) * px; float w = std::clamp((1.35 - d / r) / .35, 0., 1.); w = w * w * (3 - 2 * w); if (w > 0) { float& v = at(x, y); v += (std::clamp(v, lo, hi) - v) * w; } } } fclose(f); printf("cleaned around %d bright southern stars\n", fixed); }
  // Oxygen: northern sky only. Take away the haze left in each area so that only real structure glows.
  vector<float> ox = tiles("oiii"); float* X = ox.data(); auto lo = shrink(ox, Q); vector<float> lows(w * h); for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) { vector<float> v; for (int j = -3; j <= 3; j++) for (int i = -3; i <= 3; i++) { int yy = y + j; if (yy < 0 || yy >= h) continue; float q = lo[yy * w + (x + i + w) % w]; if (q == q) v.push_back(q); } if (v.size() < 5) continue; std::nth_element(v.begin(), v.begin() + v.size() / 5, v.end()); lows[y * w + x] = v[v.size() / 5]; }
  lows = blur(lows, w, h, 1, 2.5); const float* LO = lows.data(); float kx = kn;
  vector<float16_t> hf(out.size() * 2); float16_t* HF = hf.data(); par(GH, ^(size_t y) { for (int x = 0; x < GW; x++) { size_t i = y * GW + x; HF[2 * i] = std::min(O[i], 60000.f); float v = X[i]; int a = std::min(x / Q, w - 1), b = std::min((int)y / Q, h - 1); v = v == v ? (v - LO[b * w + a]) * kx : 0; HF[2 * i + 1] = std::clamp(v, 0.f, 60000.f); } });
  write_all("build/gas.rg16f", hf.data(), hf.size() * 2); }

int main(int c, char** v) { mkdir("build", 0755); string a = c > 1 ? v[1] : ""; if (a == "sky") sky(); else if (a == "stars") stars(); else if (a == "gas") gas(); else die("usage: prep sky | stars | gas"); }
