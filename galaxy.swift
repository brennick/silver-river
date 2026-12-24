// Silver River: works out what the sky looks like from inside the galaxy, from the numbers in light.txt, dust.txt and the other lists.
//   ./galaxy sky [--size 32768]   -> build/sky.rgb9e5   starlight and dust, in every direction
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
func save(_ b: MTLBuffer, _ n: Int, _ f: String) { try? FileManager.default.createDirectory(atPath: "build", withIntermediateDirectories: true); let o = fopen(f, "wb")!; guard fwrite(b.contents(), 1, n, o) == n else { die("can't write \(f)") }; fclose(o); print(String(format: "wrote \(f) (%d MB) after %.0f s", n / 1_000_000, Date().timeIntervalSince(start))) }

// ---- the smooth light, in front of the nearest dust and behind it
var number: [String: Float] = [:]; let lightRows = rows("light.txt"); for r in lightRows { number[String(r[0])] = Float(r[1])! }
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
func sky() { let W = Int(F("size", 32768)), H = W / 2, (fg, bg) = smoothLight(), dust = shapes(args["--shapes"] ?? "dust.txt", 8192, top: dustTop, bottom: dustBottom, .r16Float), tint = shapes(args["--tint"] ?? "tint.txt", 2048, top: dustTop, bottom: dustBottom, .rgba16Float), out = dev.makeBuffer(length: W * H * 4, options: .storageModeShared)!, p = pipe("sky"), S = max(512, W / 16)
  var u = Sky(w: UInt32(W), h: UInt32(H), gain: F("dust", 1), rough: F("rough", 0.8), warp: F("warp", 0.12), fall: F("fall", 0.72), ridge: F("ridge", 0.5), first: F("first", 0.35), grain: F("grain", 0.35), extr: number["EXTR"]!, extb: number["EXTB"]!, dtop: dustTop, dbottom: dustBottom, seed: F("seed", 7))
  for y in stride(from: 0, to: H, by: S) { for x in stride(from: 0, to: W, by: S) { u.x = UInt32(x); u.y = UInt32(y); let cb = q.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!; e.setComputePipelineState(p); e.setBuffer(out, offset: 0, index: 0); e.setBytes(&u, length: MemoryLayout<Sky>.stride, index: 1); e.setTexture(fg, index: 0); e.setTexture(bg, index: 1); e.setTexture(dust, index: 2); e.setTexture(tint, index: 3); e.dispatchThreads(MTLSize(width: S, height: S, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)); e.endEncoding(); finish(cb) } }
  save(out, W * H * 4, args["--out"] ?? "build/sky.rgb9e5") }

switch CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "" { case "sky": sky(); default: die("usage: galaxy sky") }
