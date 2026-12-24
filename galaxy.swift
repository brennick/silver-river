// Silver River: works out what the sky looks like from inside the galaxy, from the numbers in light.txt, dust.txt and the other lists.
//   ./galaxy sky [--size 32768]   -> build/sky.rgb9e5   starlight and dust, in every direction
//   ./galaxy gas                  -> build/gas.rg16f    glowing hydrogen and oxygen
//   ./galaxy stars                -> build/stars.bin    every star, and build/names.txt for the constellation lines
//   ./galaxy all                  all three
import Foundation
import Metal
import simd
setvbuf(stdout, nil, _IOLBF, 0)
var args: [String: String] = [:]; do { var i = 2; let a = CommandLine.arguments; while i + 1 < a.count { args[a[i]] = a[i + 1]; i += 2 } }
func F(_ k: String, _ d: Double) -> Float { Float(args["--" + k] ?? "") ?? Float(d) }
func die(_ s: String) -> Never { print(s); exit(1) }
let dev = MTLCreateSystemDefaultDevice()!, q = dev.makeCommandQueue()!, duty = Double(F("duty", 0.8)), start = Date()
let lib: MTLLibrary; do { let o = MTLCompileOptions(); o.mathMode = .fast; lib = try dev.makeLibrary(source: String(contentsOfFile: "galaxy.metal", encoding: .utf8), options: o) } catch { die("\(error)".split(separator: "\n").filter { $0.contains("error") }.prefix(12).joined(separator: "\n")) }
func pipe(_ n: String) -> MTLComputePipelineState { try! dev.makeComputePipelineState(function: lib.makeFunction(name: n)!) }
func finish(_ cb: MTLCommandBuffer) { cb.commit(); cb.waitUntilCompleted(); if let e = cb.error { die("GPU \(e)") }; usleep(UInt32((cb.gpuEndTime - cb.gpuStartTime) * (1 / duty - 1) * 1e6)) }   // rest between pieces, so the graphics chip is never flat out
func rows(_ f: String) -> [[Substring]] { guard let s = try? String(contentsOfFile: f, encoding: .utf8) else { die("missing \(f)") }; return s.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { $0.split(separator: " ") } }
func buffer<T>(_ v: [T]) -> MTLBuffer { dev.makeBuffer(bytes: v, length: max(16, v.count * MemoryLayout<T>.stride), options: .storageModeShared)! }
func texture(_ w: Int, _ h: Int, _ f: MTLPixelFormat, target: Bool = false) -> MTLTexture { let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false); d.usage = target ? [.shaderRead, .renderTarget] : [.shaderRead]; d.storageMode = target ? .private : .shared; return dev.makeTexture(descriptor: d)! }
func save(_ b: MTLBuffer, _ n: Int, _ f: String) { let o = fopen(f, "wb")!; guard fwrite(b.contents(), 1, n, o) == n else { die("can't write \(f)") }; fclose(o); print(String(format: "wrote \(f) (%d MB) after %.0f s", n / 1_000_000, Date().timeIntervalSince(start))) }

try? FileManager.default.createDirectory(atPath: "build", withIntermediateDirectories: true)

// ---- the smooth light, in front of the nearest dust and behind it
var number: [String: Float] = [:]; let lightRows = rows("measured/light.txt"); for r in lightRows { number[String(r[0])] = Float(r[1])! }
func smoothLight(_ w: Int = 2048) -> (MTLTexture, MTLTexture) { let h = w / 2, b = dev.makeBuffer(length: w * h * 32, options: .storageModeShared)!; var u = [UInt8](); for v in [w, h, 260, 0] { withUnsafeBytes(of: UInt32(v)) { u += $0 } }; for r in lightRows { withUnsafeBytes(of: Float(r[1])!) { u += $0 } }
  let cb = q.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!; e.setComputePipelineState(pipe("light")); e.setBuffer(b, offset: 0, index: 0); e.setBytes(u, length: u.count, index: 1); e.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)); e.endEncoding(); finish(cb)
  let f = texture(w, h, .rgba32Float), g = texture(w, h, .rgba32Float), p = b.contents().bindMemory(to: SIMD4<Float>.self, capacity: w * h * 2); for (k, t) in [f, g].enumerated() { var v = [SIMD4<Float>](repeating: SIMD4(), count: w * h); for i in 0..<w * h { v[i] = p[2 * i + k] }; t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: v, bytesPerRow: w * 16) }; return (f, g) }

// ---- shapes: a list of soft ellipses drawn into one sheet
struct Sheet { var w: Float, h: Float, top: Float, bottom: Float, gain: Float = 1, grow: Float = 0, wrap: Float = 0, pad: Float = 0 }
func shapes(_ file: String, _ w: Int, top: Float, bottom: Float, _ f: MTLPixelFormat) -> MTLTexture { var v = [Float](); for r in rows(file) { let n = r.map { Float($0)! }; v += n + [Float](repeating: 0, count: 8 - n.count) }; let count = v.count / 8, h = Int(Float(w) * (top - bottom) / 360), t = texture(w, h, f, target: true), d = MTLRenderPipelineDescriptor()
  d.vertexFunction = lib.makeFunction(name: "shape_v")!; d.fragmentFunction = lib.makeFunction(name: "shape_f")!; let c = d.colorAttachments[0]!; c.pixelFormat = f; c.isBlendingEnabled = true; c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
  let rp = MTLRenderPassDescriptor(); rp.colorAttachments[0].texture = t; rp.colorAttachments[0].loadAction = .clear; rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0); rp.colorAttachments[0].storeAction = .store; var u = Sheet(w: Float(w), h: Float(h), top: top, bottom: bottom)
  let cb = q.makeCommandBuffer()!, e = cb.makeRenderCommandEncoder(descriptor: rp)!; e.setRenderPipelineState(try! dev.makeRenderPipelineState(descriptor: d)); e.setVertexBuffer(buffer(v), offset: 0, index: 0); e.setVertexBytes(&u, length: MemoryLayout<Sheet>.stride, index: 1); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count * 2); e.endEncoding(); finish(cb); print("\(count) shapes from \(file)"); return t }
let dustTop: Float = 51.33, dustBottom: Float = -51.33

struct Sky { var w: UInt32, h: UInt32, x: UInt32 = 0, y: UInt32 = 0; var ax: Float = 0, gain: Float, rough: Float, warp: Float, fall: Float, ridge: Float, first: Float, grain: Float, extr: Float, extb: Float, gw: Float = 0, gh: Float = 0, dtop: Float, dbottom: Float, seed: Float, pad: Float = 0 }
func sky() { let W = Int(F("size", 32768)), H = W / 2, (fg, bg) = smoothLight(), dust = shapes(args["--shapes"] ?? "measured/dust.txt", 8192, top: dustTop, bottom: dustBottom, .r16Float), tint = shapes(args["--tint"] ?? "measured/tint.txt", 2048, top: dustTop, bottom: dustBottom, .rgba16Float), glow = shapes(args["--glow"] ?? "measured/glow.txt", 16384, top: dustTop, bottom: dustBottom, .rgba16Float), out = dev.makeBuffer(length: W * H * 4, options: .storageModeShared)!, p = pipe("sky"), S = max(512, W / 16)
  var u = Sky(w: UInt32(W), h: UInt32(H), gain: F("dust", 1), rough: F("rough", 0.8), warp: F("warp", 0.12), fall: F("fall", 0.82), ridge: F("ridge", 0.66), first: F("first", 0.35), grain: F("grain", 1), extr: number["EXTR"]!, extb: number["EXTB"]!, dtop: dustTop, dbottom: dustBottom, seed: F("seed", 7))
  for y in stride(from: 0, to: H, by: S) { for x in stride(from: 0, to: W, by: S) { u.x = UInt32(x); u.y = UInt32(y); let cb = q.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!; e.setComputePipelineState(p); e.setBuffer(out, offset: 0, index: 0); e.setBytes(&u, length: MemoryLayout<Sky>.stride, index: 1); e.setTexture(fg, index: 0); e.setTexture(bg, index: 1); e.setTexture(dust, index: 2); e.setTexture(tint, index: 3); e.setTexture(glow, index: 4); e.dispatchThreads(MTLSize(width: S, height: S, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)); e.endEncoding(); finish(cb) } }
  save(out, W * H * 4, args["--out"] ?? "build/sky.rgb9e5") }

func gas() { let W = Int(F("size", 32768)), H = W / 4, map = shapes(args["--shapes"] ?? "measured/gas.txt", 16384, top: 45, bottom: -45, .rg16Float), out = dev.makeBuffer(length: W * H * 4, options: .storageModeShared)!, p = pipe("gas"), S = max(512, W / 16)
  var u = Sky(w: UInt32(W), h: UInt32(H), gain: 1, rough: F("rough", 0.55), warp: F("warp", 0.10), fall: F("fall", 0.8), ridge: F("ridge", 0.55), first: F("first", 0.35), grain: 0, extr: 1, extb: 1, dtop: 45, dbottom: -45, seed: F("seed", 7))
  for y in stride(from: 0, to: H, by: S) { for x in stride(from: 0, to: W, by: S) { u.x = UInt32(x); u.y = UInt32(y); let cb = q.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!; e.setComputePipelineState(p); e.setBuffer(out, offset: 0, index: 0); e.setBytes(&u, length: MemoryLayout<Sky>.stride, index: 1); e.setTexture(map, index: 0); e.dispatchThreads(MTLSize(width: S, height: S, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)); e.endEncoding(); finish(cb) } }
  save(out, W * H * 4, args["--out"] ?? "build/gas.rg16f") }

// ---- stars: the ones you can see by eye come from a list, the other 2.7 million are placed by chance, as many as there really are in each part of the sky
struct Star { var x: Float, y: Float, z: Float, d: Float, r: Float, g: Float, b: Float, mag: Float }   // direction, distance in light years, colour of brightness 1, magnitude
struct Dice: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
  mutating func roll() -> Double { Double(next() >> 11) / 9007199254740992 }
  mutating func pick(_ total: [Double]) -> Int { let x = roll() * total.last!; var a = 0, b = total.count - 1; while a < b { let m = (a + b) / 2; if total[m] > x { b = m } else { a = m + 1 } }; return a }   // from running totals
  mutating func count(_ mean: Double) -> Int { if mean > 60 { return max(0, Int((mean + mean.squareRoot() * (-2 * log(1 - roll())).squareRoot() * cos(2 * Double.pi * roll())).rounded())) }; var p = exp(-mean), t = p, n = 0; let x = roll(); while x > t && n < 400 { n += 1; p *= mean / Double(n); t += p }; return n } }
func star(_ l: Double, _ b: Double, _ d: Double, _ bv: Double, _ mag: Double) -> Star { let k = Double.pi / 180, v = min(2.4, max(-0.32, bv)), T = min(30000, max(2400, 4600 * (1 / (0.92 * v + 1.7) + 1 / (0.92 * v + 0.62))))   // colour index -> temperature -> colour of a glowing body, in linear Display P3
  let i = 1e3 / T, x = T < 4000 ? -0.2661239 * i * i * i - 0.2343589 * i * i + 0.8776956 * i + 0.179910 : -3.0258469 * i * i * i + 2.1070379 * i * i + 0.2226347 * i + 0.240390, y = T < 2222 ? 0.409 : T < 4000 ? ((-0.9549476 * x - 1.37418593) * x + 2.09137015) * x - 0.16748867 : ((3.0817580 * x - 5.87338670) * x + 3.75112997) * x - 0.37001483
  let X = x / y, Z = (1 - x - y) / y, r = 2.4934969 * X - 0.9313836 - 0.4027108 * Z, g = -0.8294890 * X + 1.7626641 + 0.0236247 * Z, q = 0.0358458 * X - 0.0761724 + 0.9568845 * Z, w = 0.229 * r + 0.692 * g + 0.079 * q
  return Star(x: Float(cos(b * k) * cos(l * k)), y: Float(cos(b * k) * sin(l * k)), z: Float(sin(b * k)), d: Float(d), r: Float(max(0, r / w)), g: Float(max(0, g / w)), b: Float(max(0, q / w)), mag: Float(mag)) }
func stars() { var all = [Star](), names = "", dice = Dice(s: UInt64(F("seed", 7))); for r in rows("measured/stars.txt") { let v = r.prefix(5).map { Double($0)! }; if r[6] != "-" { names += "\(r[5]) \(r[6]) \(all.count) \(r[4]) \(r.dropFirst(7).joined(separator: " "))\n" }; all.append(star(v[0], v[1], v[2], v[3], v[4])) }; let bright = all.count
  var perMag = [[Double]](repeating: [], count: 12), kinds = [[Double]](repeating: [Double](repeating: 0, count: 208), count: 64); for r in rows("measured/counts.txt") { let v = r.map { Int($0)! }; for d in 0..<13 { kinds[v[0] * 4 + v[1]][v[2] * 13 + d] = Double(v[3 + d]) } }
  func total(_ v: [Double]) -> [Double] { var t = 0.0; return v.map { t += $0; return t } }
  let groups = [0..<6, 6..<10, 10..<16]; for g in 0..<3 { for a in 0..<4 { perMag[g * 4 + a] = total(groups[g].map { kinds[$0 * 4 + a].reduce(0, +) }) } }; let sums = kinds.map(total)
  let W = 2048, H = 1024, t = shapes("measured/density.txt", W, top: 90, bottom: -90, .rgba32Float), back = dev.makeBuffer(length: W * H * 16, options: .storageModeShared)!, cb = q.makeCommandBuffer()!, e = cb.makeBlitCommandEncoder()!; e.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: W, height: H, depth: 1), to: back, destinationOffset: 0, destinationBytesPerRow: W * 16, destinationBytesPerImage: W * H * 16); e.endEncoding(); finish(cb); let D = back.contents().bindMemory(to: SIMD4<Float>.self, capacity: W * H)
  let cell = 360 / Double(W); for y in 0..<H { let mid = abs(90 - (Double(y) + 0.5) * cell), a = mid < 5 ? 0 : mid < 15 ? 1 : mid < 35 ? 2 : 3, area = cell * cell * cos(mid * .pi / 180); for x in 0..<W { for g in 0..<3 { let s = Double(max(0, D[y * W + x][g])), n = dice.count(s * s * area); for _ in 0..<n { let m = groups[g].lowerBound + dice.pick(perMag[g * 4 + a]), k = dice.pick(sums[m * 4 + a]), far = k % 13 == 12
    all.append(star(180 - (Double(x) + dice.roll()) * cell, 90 - (Double(y) + dice.roll()) * cell, far ? 6500 : pow(10, 1.4 + 0.22 * (Double(k % 13) + dice.roll())), -0.3 + 0.15 * (Double(k / 13) + dice.roll()), 6.5 + 0.5 * (Double(m) + pow(dice.roll(), 0.75)))) } } } }
  let faint = all[bright...].sorted { $0.mag < $1.mag }; all.replaceSubrange(bright..., with: faint); try! names.write(toFile: "build/names.txt", atomically: true, encoding: .utf8); print("\(bright) stars from the list, \(all.count - bright) placed"); save(buffer(all), all.count * 32, args["--out"] ?? "build/stars.bin") }

switch CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "" { case "sky": sky(); case "gas": gas(); case "stars": stars(); case "all": stars(); gas(); sky(); default: die("usage: galaxy sky | gas | stars | all") }
