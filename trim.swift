// trim <in.mov> <out.mov> <frames>: drops the lead-in from the start of a video without compressing it again. The cut must fall on a key frame.
import AVFoundation
let a = CommandLine.arguments, drop = Int(a[3])!, asset = AVURLAsset(url: URL(fileURLWithPath: a[1])), out = URL(fileURLWithPath: a[2]), done = DispatchSemaphore(value: 0); try? FileManager.default.removeItem(at: out)
func fail(_ s: String) -> Never { print("trim: \(s)"); exit(1) }
Task {
  let t = try! await asset.loadTracks(withMediaType: .video)[0], (fd, fr, dur, scale) = try! await t.load(.formatDescriptions, .nominalFrameRate, .timeRange, .naturalTimeScale)
  let r = try! AVAssetReader(asset: asset), o = AVAssetReaderTrackOutput(track: t, outputSettings: nil); o.alwaysCopiesSampleData = false; r.add(o); r.startReading()
  let w = try! AVAssetWriter(outputURL: out, fileType: .mov); w.shouldOptimizeForNetworkUse = true; let i = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: fd[0]); i.expectsMediaDataInRealTime = false; i.mediaTimeScale = scale; w.add(i); guard w.startWriting() else { fail("\(w.error!)") }; w.startSession(atSourceTime: .zero)
  let frame = CMTime(value: CMTimeValue(scale) / CMTimeValue(fr.rounded()), timescale: scale), first = CMTime(value: CMTimeValue(drop) * frame.value, timescale: scale); var on = false, n = 0, key: CMSampleBuffer?, start: CMTime?
  func put(_ b: CMSampleBuffer, decode: CMTime) { if start == nil { start = decode }; var ti = CMSampleTimingInfo(duration: frame, presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(b) - first, decodeTimeStamp: decode - start!), c: CMSampleBuffer?
    CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: b, sampleTimingEntryCount: 1, sampleTimingArray: &ti, sampleBufferOut: &c); while !i.isReadyForMoreMediaData { usleep(500) }; if !i.append(c!) { fail("\(String(describing: w.error))") }; n += 1 }
  while let b = o.copyNextSampleBuffer() { if CMSampleBufferGetNumSamples(b) == 0 { continue }; let p = CMSampleBufferGetPresentationTimeStamp(b)
    if !on { guard p == first else { continue }; let at = CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[String: Any]]; guard at?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool != true else { fail("frame \(drop) isn't a key frame") }; on = true }
    if p < first { continue }   // stored after the key frame but shown before it, so part of the lead-in; no later frame refers to these
    if let k = key { key = nil; put(k, decode: CMSampleBufferGetDecodeTimeStamp(b) - frame) } else if n == 0 { key = b; continue }   // the key frame moves up to where the dropped frames were, so the timing stays even
    put(b, decode: CMSampleBufferGetDecodeTimeStamp(b)) }
  guard r.status == .completed, on else { fail("couldn't read \(a[1])") }
  i.markAsFinished(); w.endSession(atSourceTime: dur.duration - first); await w.finishWriting(); guard w.status == .completed else { fail("\(String(describing: w.error))") }; print("cut the lead-in, \(n) frames left"); done.signal() }
done.wait()
