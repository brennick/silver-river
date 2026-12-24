// Silver River: flies a camera around the real Milky Way and writes stills or video.
import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import VideoToolbox
import simd
setvbuf(stdout, nil, _IOLBF, 0)
struct U { var R = SIMD4<Float>(), Up = SIMD4<Float>(), F = SIMD4<Float>(), pos = SIMD4<Float>(), lens = SIMD4<Float>(), sky = SIMD4<Float>(), star = SIMD4<Float>(), look = SIMD4<Float>(), tone = SIMD4<Float>(); var dims = SIMD4<UInt32>() }
var args: [String: String] = [:]; do { var i = 1; let a = CommandLine.arguments; while i + 1 < a.count { args[a[i]] = a[i + 1]; i += 2 } }
func D(_ k: String, _ d: Double) -> Double { Double(args["--" + k] ?? "") ?? d }
let W = Int(D("w", 1920)), H = Int(D("h", 1080)), dur = D("dur", 240), fps = Int(D("fps", 240)), duty = D("duty", 0.8), N = Int(dur * Double(fps))
let dev = MTLCreateSystemDefaultDevice()!, q = dev.makeCommandQueue()!, rad = Double.pi / 180
let lib: MTLLibrary; do { let o = MTLCompileOptions(); o.mathMode = .fast; lib = try dev.makeLibrary(source: String(contentsOfFile: args["--shader"] ?? "space.metal", encoding: .utf8), options: o) } catch { print("\(error)".split(separator: "\n").filter { $0.contains("error") }.prefix(12).joined(separator: "\n")); exit(1) }
func pipe(_ n: String) -> MTLComputePipelineState { try! dev.makeComputePipelineState(function: lib.makeFunction(name: n)!) }
func tex(_ w: Int, _ h: Int, _ f: MTLPixelFormat, target: Bool = false) -> MTLTexture { let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false); d.usage = target ? [.shaderRead, .shaderWrite, .renderTarget] : [.shaderRead, .shaderWrite]; d.storageMode = .private; return dev.makeTexture(descriptor: d)! }
func run(_ cb: MTLCommandBuffer, _ p: MTLComputePipelineState, _ t: [MTLTexture], _ w: Int, _ h: Int, _ u: U? = nil) { let e = cb.makeComputeCommandEncoder()!; e.setComputePipelineState(p); for (i, x) in t.enumerated() { e.setTexture(x, index: i) }; if var v = u { e.setBytes(&v, length: MemoryLayout<U>.stride, index: 0) }; e.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)); e.endEncoding() }

// ---- layers
func load(_ path: String, _ f: MTLPixelFormat, _ bpp: Int, _ shape: Int) -> MTLTexture {   // four overlapping slices with mipmaps
  guard let m = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { print("missing \(path): run ./build.sh and ./galaxy first"); exit(1) }
  let W0 = Int((Double(m.count / bpp * shape)).squareRoot().rounded()), h = W0 / shape, inner = W0 / 4, pad = W0 / 512, sw = inner + 2 * pad, d = MTLTextureDescriptor(); d.textureType = .type2DArray; d.pixelFormat = f; d.width = sw; d.height = h; d.arrayLength = 4; d.mipmapLevelCount = 6; d.usage = [.shaderRead, .renderTarget]; d.storageMode = .shared
  let t = dev.makeTexture(descriptor: d)!; m.withUnsafeBytes { p in DispatchQueue.concurrentPerform(iterations: 4 * h / 256) { k in let s = k % 4, y = k / 4 * 256; var b = [UInt8](repeating: 0, count: sw * 256 * bpp)
    b.withUnsafeMutableBytes { o in for r in 0..<256 { let row = (y + r) * W0 * bpp; for (dst, src, n) in [(0, (s * inner - pad + W0) % W0, pad), (pad, s * inner, inner), (pad + inner, (s + 1) * inner % W0, pad)] { memcpy(o.baseAddress! + (r * sw + dst) * bpp, p.baseAddress! + row + src * bpp, n * bpp) } } }
    t.replace(region: MTLRegionMake2D(0, y, sw, 256), mipmapLevel: 0, slice: s, withBytes: b, bytesPerRow: sw * bpp, bytesPerImage: 0) } }
  let cb = q.makeCommandBuffer()!, e = cb.makeBlitCommandEncoder()!; e.generateMipmaps(for: t); e.endEncoding(); cb.commit(); cb.waitUntilCompleted(); if let e = cb.error { print("GPU", e); exit(1) }; return t }
let t0 = Date(), skyT = load(args["--sky"] ?? "build/sky.rgb9e5", .rgb9e5Float, 4, 2), gasT = load(args["--gasmap"] ?? "build/gas.rg16f", .rg16Float, 4, 4)
let starD = try! Data(contentsOf: URL(fileURLWithPath: args["--starmap"] ?? "build/stars.bin")), starN = starD.count / 32, starB = starD.withUnsafeBytes { dev.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)! }
let starP = starB.contents().bindMemory(to: Float.self, capacity: starN * 8)

// ---- constellation figures, from figures.txt
struct Line { var a: UInt32, b: UInt32, group: UInt32, pad: UInt32 = 0 }
var lines: [Line] = [], centres: [SIMD3<Double>] = [], figures: [String] = []
do { var ids: [String: (UInt32, Double)] = [:]; for l in (try! String(contentsOfFile: args["--names"] ?? "build/names.txt", encoding: .utf8)).split(separator: "\n") { let f = l.split(separator: " "); let base = String(f[1].split(separator: "-")[0]); for k in ["\(f[0]).\(f[1].replacingOccurrences(of: "-", with: ""))", "\(f[0]).\(base)"] { let m = Double(f[3])!; if ids[k] == nil || ids[k]!.1 > m { ids[k] = (UInt32(f[2])!, m) } } }
  for l in ((try? String(contentsOfFile: "figures.txt", encoding: .utf8)) ?? "").split(separator: "\n") where !l.hasPrefix("#") { let w = l.split(separator: " ").map(String.init), g = UInt32(figures.count); var sum = SIMD3<Double>(), used = Set<UInt32>(); figures.append(w[0])
    for path in w.dropFirst() { var last: UInt32?; for s in path.split(separator: "-") { let key = s.contains(".") ? String(s) : "\(w[0]).\(s)"; guard let i = ids[key]?.0 else { print("figures.txt: no star \(key)"); last = nil; continue }; if let p = last { lines.append(Line(a: p, b: i, group: g)) }; last = i; if used.insert(i).inserted { let k = Int(i) * 8; sum += SIMD3(Double(starP[k]), Double(starP[k + 1]), Double(starP[k + 2])) } } }
    centres.append(simd_length(sum) > 0 ? simd_normalize(sum) : SIMD3(0, 0, 1)) } }
let lineB = lines.isEmpty ? nil : dev.makeBuffer(bytes: lines, length: lines.count * 16, options: .storageModeShared)
print(String(format: "loaded %d stars, %d figures in %.1fs", starN, figures.count, Date().timeIntervalSince(t0)))

// ---- camera: once around the galaxy, keeping close to the plane but dipping towards the best constellations
let pole = simd_normalize(SIMD3(cos(27.12825 * rad) * cos(122.93192 * rad), cos(27.12825 * rad) * sin(122.93192 * rad), sin(27.12825 * rad)))
struct Key { var l: Double, b: Double, fov: Double, exp: Double, slow: Double }   // galactic longitude: latitude, field of view, exposure, time spent there
let keys: [Key] = (try! String(contentsOfFile: args["--path"] ?? "path.txt", encoding: .utf8)).split(separator: "\n").filter { !$0.hasPrefix("#") }.map { let f = $0.split(separator: " ").map { Double($0)! }; return Key(l: f[0], b: f[1], fov: f[2], exp: f[3], slow: f[4]) }
let l0 = D("start", 352), upright = D("upright", 0.6), orbit = D("orbit", 8), tight = D("tight", 14)
func look(_ l: Double) -> (Double, Double, Double) { var s = (0.0, 0.0, 0.0), w = 0.0; for k in keys { let g = exp(tight * (cos((l - k.l) * rad) - 1)); s.0 += g * k.b; s.1 += g * k.fov; s.2 += g * k.exp; w += g }; return (s.0 / w, s.1 / w, s.2 / w) }
let clock: [Double] = { var c = [0.0]; for i in 0..<7200 { let l = l0 + (Double(i) + 0.5) / 20; var s = 0.0, w = 0.0; for k in keys { let g = exp(tight * (cos((l - k.l) * rad) - 1)); s += g * k.slow; w += g }; c.append(c.last! + s / w) }; return c.map { $0 / c.last! } }()   // share of the loop passed by each twentieth of a degree
func longitude(_ ph: Double) -> Double { let p = ph - floor(ph); var a = 0, b = 7200; while b - a > 1 { let m = (a + b) / 2; if clock[m] <= p { a = m } else { b = m } }
  func at(_ i: Int) -> Double { let k = (i % 7200 + 7200) % 7200; return clock[k] + Double((i - k) / 7200) }   // cubic through the table, so the speed never steps
  func inv(_ i: Int) -> Double { 2 / ((at(i + 1) - at(i - 1))) }; let h = at(a + 1) - at(a), t = (p - at(a)) / h, m0 = inv(a) * h, m1 = inv(a + 1) * h, d = t * t * (3 - 2 * t) + m0 * t * (1 - t) * (1 - t) - m1 * t * t * (1 - t); return l0 + (Double(a) + d) / 20 }
func phase(ofLongitude l: Double) -> Double { let x = (l - l0).truncatingRemainder(dividingBy: 360), y = (x < 0 ? x + 360 : x) * 20, i = min(7199, Int(y)); return clock[i] + (clock[i + 1] - clock[i]) * (y - Double(i)) }
func camera(_ ph: Double) -> (U, [Float]) { let l = longitude(ph); var (b, fov, ex) = look(l); if let v = args["--fov"] { fov = Double(v)! }; if let v = args["--b"] { b = Double(v)! }; ex *= D("exp", 1)
  let F = SIMD3(cos(b * rad) * cos(l * rad), cos(b * rad) * sin(l * rad), sin(b * rad)); let R0 = simd_normalize(SIMD3(sin(l * rad), -cos(l * rad), 0)), U0 = simd_cross(R0, F)
  let ang = atan2(simd_dot(pole, R0), simd_dot(pole, U0)) * upright + D("roll", 0) * rad, Up = U0 * cos(ang) + R0 * sin(ang), R = simd_cross(F, Up)   // lean from galactic north towards celestial north
  var u = U(); func v4(_ v: SIMD3<Double>, _ w: Double) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), Float(w)) }; let t = tan(fov * rad / 2), s = Double(W) / 4096
  u.R = v4(R, D("oxygen", 1.2)); u.Up = v4(Up, D("soften", 1.8)); u.F = v4(F, 0); u.pos = v4(SIMD3(cos(l * rad), sin(l * rad), 0) * orbit, D("soft", 60)); u.lens = SIMD4(Float(t), Float(t * Double(H) / Double(W)), Float(ex), Float(D("vig", 0.5)))
  let px = 2 * t / Double(W); u.sky = SIMD4(Float(D("map", 26)), Float(D("gas", 0.00078)), Float(D("stars", 1) * 2.2e-6 * D("map", 26) / (px * px)), Float(D("glow", 0.22)))
  u.star = SIMD4(Float(max(1.0, D("size", 2.0) * s)), Float(D("wing", 2.6)), Float(D("tint", 1.35)), Float(D("lift", 0.9))); u.look = SIMD4(Float(D("black", 0.024)), Float(D("stretch", 4)), Float(D("sat", 0.93)), Float(D("lines", 0))); u.dims = SIMD4(UInt32(W), UInt32(H), 0, 0); u.tone = SIMD4(Float(D("wr", 1.0)), 1, Float(D("wb", 1.09)), Float(D("contrast", 1.5)))
  let vis = centres.map { c -> Float in let a = acos(max(-1, min(1, simd_dot(c, F)))) / rad, x = max(0, min(1, (D("reach", 24) - a) / 9)); return Float(x * x * (3 - 2 * x)) }; return (u, vis) }

// ---- one frame
let pS = pipe("render_sky"), pH = pipe("halo_source"), pD = pipe("downsample"), pU = pipe("upsample"), pG = pipe("grade"), pY = pipe("to_yuv")
func draw(_ v: String, _ f: String, _ F: MTLPixelFormat) -> MTLRenderPipelineState { let d = MTLRenderPipelineDescriptor(); d.vertexFunction = lib.makeFunction(name: v)!; d.fragmentFunction = lib.makeFunction(name: f)!; let c = d.colorAttachments[0]!; c.pixelFormat = F; c.isBlendingEnabled = true; c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one; return try! dev.makeRenderPipelineState(descriptor: d) }
let pStar = draw("star_v", "star_f", .rgba16Float), pLine = draw("line_v", "line_f", .rgba16Float)
let NB = 7, hdr = tex(W, H, .rgba16Float), starT = tex(W, H, .rgba16Float, target: true), ldr = tex(W, H, .rgba16Float); var dn: [MTLTexture] = [], up: [MTLTexture] = []; do { var w = W, h = H; for _ in 0..<NB { w = max(1, w / 2); h = max(1, h / 2); dn.append(tex(w, h, .rgba16Float)); up.append(tex(w, h, .rgba16Float)) } }
func frame(_ cb: MTLCommandBuffer, _ ph: Double) { var (u, vis) = camera(ph); run(cb, pS, [skyT, gasT, hdr], W, H, u)
  let rp = MTLRenderPassDescriptor(); rp.colorAttachments[0].texture = starT; rp.colorAttachments[0].loadAction = .clear; rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0); rp.colorAttachments[0].storeAction = .store; let e = cb.makeRenderCommandEncoder(descriptor: rp)!
  e.setVertexBuffer(starB, offset: 0, index: 0); e.setVertexBytes(&u, length: MemoryLayout<U>.stride, index: 1); e.setFragmentBytes(&u, length: MemoryLayout<U>.stride, index: 1); if D("stars", 1) > 0 { e.setRenderPipelineState(pStar); e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: starN) }
  if D("lines", 0) > 0, let lb = lineB { e.setRenderPipelineState(pLine); e.setVertexBuffer(lb, offset: 0, index: 2); e.setVertexBytes(&vis, length: vis.count * 4, index: 3); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: lines.count) }; e.endEncoding()
  var src = starT; for i in 0..<NB { run(cb, i == 0 ? pH : pD, [src, dn[i]], dn[i].width, dn[i].height); src = dn[i] }; var lo = dn[NB - 1]; for i in stride(from: NB - 2, through: 0, by: -1) { run(cb, pU, [lo, dn[i], up[i]], up[i].width, up[i].height); lo = up[i] }; run(cb, pG, [hdr, lo, ldr, starT], W, H, u) }

if let out = args["--png"] { for (k, ps) in (args["--phases"] ?? "0").split(separator: ",").enumerated() {
  let ph = ps.hasPrefix("l") ? phase(ofLongitude: Double(ps.dropFirst())!) : Double(ps)!, cb = q.makeCommandBuffer()!; frame(cb, ph); let bpr = W * 8, buf = dev.makeBuffer(length: bpr * H, options: .storageModeShared)!, b = cb.makeBlitCommandEncoder()!
  b.copy(from: ldr, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: W, height: H, depth: 1), to: buf, destinationOffset: 0, destinationBytesPerRow: bpr, destinationBytesPerImage: bpr * H); b.endEncoding(); cb.commit(); cb.waitUntilCompleted(); if let e = cb.error { print(e) }; usleep(UInt32((cb.gpuEndTime - cb.gpuStartTime) * (1 / duty - 1) * 1e6))
  let f = buf.contents().bindMemory(to: Float16.self, capacity: W * H * 4); var o = [UInt16](repeating: 65535, count: W * H * 4), sum = 0.0; for i in 0..<W * H * 4 where i % 4 != 3 { let v = max(0, min(1, Float(f[i]))); sum += Double(v); o[i] = UInt16(v * 65535) }; print(String(format: "%@  gpu %.1f ms  mean level %.3f", String(ps), (cb.gpuEndTime - cb.gpuStartTime) * 1000, sum / Double(W * H * 3)))
  let data = o.withUnsafeBytes { Data($0) } as CFData; let img = CGImage(width: W, height: H, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: bpr, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue), provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out.replacingOccurrences(of: "%", with: "\(k)")) as CFURL, UTType.png.identifier as CFString, 1, nil)!; CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d) }
  exit(0) }

// ---- video: 10-bit HEVC in Display P3, layered so macOS can ease it to a stop
let first = Int(D("from", 0)), count = Int(D("frames", Double(N))), url = URL(fileURLWithPath: args["--out"]!); try? FileManager.default.removeItem(at: url)
let wr = try! AVAssetWriter(outputURL: url, fileType: .mov); wr.shouldOptimizeForNetworkUse = true
let rate: [String: Any] = args["--mbps"] != nil ? [AVVideoAverageBitRateKey: D("mbps", 60) * 1e6] : [AVVideoQualityKey: D("q", 0.8)]
let inp = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: W, AVVideoHeightKey: H, AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65, AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
  AVVideoCompressionPropertiesKey: rate.merging([AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String, AVVideoExpectedSourceFrameRateKey: fps, AVVideoMaxKeyFrameIntervalKey: fps * 5, "BaseLayerFrameRate": D("base", 15), AVVideoAllowFrameReorderingKey: true]) { a, _ in a }]); inp.expectsMediaDataInRealTime = false; inp.mediaTimeScale = 240000
let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: inp, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H, kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]])
wr.add(inp); guard wr.startWriting() else { print(wr.error!); exit(1) }; wr.startSession(atSourceTime: .zero); var tc: CVMetalTextureCache?; CVMetalTextureCacheCreate(nil, nil, dev, [kCVMetalTextureUsage as String: NSNumber(value: MTLTextureUsage([.shaderRead, .shaderWrite]).rawValue)] as CFDictionary, &tc)
let t1 = Date(); var warm = Date(), mark = Date(), pace = 0.0; for n in 0..<count { autoreleasepool { var pb: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &pb); var y: CVMetalTexture?, c: CVMetalTexture?
  CVMetalTextureCacheCreateTextureFromImage(nil, tc!, pb!, nil, .r16Unorm, W, H, 0, &y); CVMetalTextureCacheCreateTextureFromImage(nil, tc!, pb!, nil, .rg16Unorm, W / 2, H / 2, 1, &c)
  let cb = q.makeCommandBuffer()!; frame(cb, Double((first + n) % N) / Double(N)); run(cb, pY, [ldr, CVMetalTextureGetTexture(y!)!, CVMetalTextureGetTexture(c!)!], W / 2, H / 2); cb.commit(); cb.waitUntilCompleted(); if let e = cb.error { print("GPU", e); exit(1) }; let g = cb.gpuEndTime - cb.gpuStartTime
  while !inp.isReadyForMoreMediaData { usleep(500) }; if !ad.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(n) * CMTimeValue(240000 / fps), timescale: 240000)) { print("append", wr.error as Any); exit(1) }
if n == 119 { warm = Date() }; if n == 479 { pace = Date().timeIntervalSince(warm) / 360 / duty; mark = Date() }   // time some frames at full speed, then hold to a share of that so the laptop is never flat out
  if duty < 1 && n > 479 { let wait = mark.addingTimeInterval(Double(n - 479) * pace).timeIntervalSinceNow; if wait > 0 { usleep(UInt32(wait * 1e6)) } else if wait < -1 { mark = Date().addingTimeInterval(-Double(n - 479) * pace) } }
  if (n + 1) % (fps * 5) == 0 || n == count - 1 { let el = Date().timeIntervalSince(t1); print(String(format: "%d/%d  %.1f ms/frame (gpu %.1f)  left %.1f min", n + 1, count, el / Double(n + 1) * 1000, g * 1000, el / Double(n + 1) * Double(count - n - 1) / 60)) } } }
inp.markAsFinished(); wr.endSession(atSourceTime: CMTime(value: CMTimeValue(count) * CMTimeValue(240000 / fps), timescale: 240000)); let sm = DispatchSemaphore(value: 0); wr.finishWriting { sm.signal() }; sm.wait(); print(wr.status == .completed ? "done \(url.path)" : "FAILED \(String(describing: wr.error))"); if wr.status != .completed { exit(1) }
