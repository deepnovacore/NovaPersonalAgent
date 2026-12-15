import AVFoundation
import Flutter

/// Shrinks a portrait's idle video to what a 116 pt circle needs: H.264,
/// SDR, at most 30 fps, short side at most `maxSide`, no sound. A phone's
/// 4K HEVC/HDR clip otherwise decodes at full size for a small avatar and
/// slows the whole app (feedback 12-14).
///
/// `shrink {src, dst, maxSide}` answers true once `dst` is written, false
/// when `src` is already small enough; an error when it cannot be read or
/// written (the caller keeps `src`).
enum AvatarVideoTranscoder {
  static func install(registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "nova/avatar_video/v1", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, reply in
      guard call.method == "shrink",
            let args = call.arguments as? [String: Any],
            let src = args["src"] as? String,
            let dst = args["dst"] as? String else {
        reply(FlutterMethodNotImplemented)
        return
      }
      let maxSide = CGFloat((args["maxSide"] as? NSNumber)?.doubleValue ?? 480)
      Task {
        do {
          let wrote = try await shrink(src: URL(fileURLWithPath: src), dst: URL(fileURLWithPath: dst), maxSide: maxSide)
          await MainActor.run { reply(wrote) }
        } catch {
          await MainActor.run {
            reply(FlutterError(code: "avatar_video_shrink_failed", message: error.localizedDescription, details: nil))
          }
        }
      }
    }
  }

  struct Failure: LocalizedError {
    let errorDescription: String?
  }

  static func shrink(src: URL, dst: URL, maxSide: CGFloat) async throws -> Bool {
    let asset = AVURLAsset(url: src)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      throw Failure(errorDescription: "no video track")
    }
    let (natural, transform, fps, formats) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
    // The rotated frame's bounding box: what is shown, also for a rotation
    // that is not a right angle (a plain size transform would crop it).
    let box = CGRect(origin: .zero, size: natural).applying(transform)
    let width = box.width, height = box.height
    let short = min(width, height)
    let h264 = formats.allSatisfy { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_H264 }
    let hdr = formats.contains { format in
      let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
      return transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
        || transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
    }
    let hasAudio = !(try await asset.loadTracks(withMediaType: .audio)).isEmpty
    if short <= maxSide && h264 && !hdr && fps.rounded() <= 30 && !hasAudio { return false }

    // Video only: the avatar is muted anyway.
    let composition = AVMutableComposition()
    guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
      throw Failure(errorDescription: "composition failed")
    }
    let duration = try await asset.load(.duration)
    try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)

    let scale = short > maxSide ? maxSide / short : 1
    // Even dimensions: H.264 encoders round odd ones and may refuse them.
    let render = CGSize(width: (width * scale / 2).rounded() * 2, height: (height * scale / 2).rounded() * 2)
    // The source's rotation first, then its offset back into view, then the scale.
    let placed = transform
      .concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
      .concatenating(CGAffineTransform(scaleX: scale, y: scale))
    let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
    layer.setTransform(placed, at: .zero)
    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
    instruction.layerInstructions = [layer]
    let video = AVMutableVideoComposition()
    video.renderSize = render
    video.frameDuration = CMTime(value: 1, timescale: CMTimeScale(min(max(fps.rounded(), 1), 30)))
    video.instructions = [instruction]
    // Tone-mapped to SDR: HDR in a small circle only costs decode time.
    video.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    video.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

    guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
      throw Failure(errorDescription: "export unavailable")
    }
    try? FileManager.default.removeItem(at: dst)
    export.outputURL = dst
    export.outputFileType = .mp4
    export.videoComposition = video
    export.shouldOptimizeForNetworkUse = true
    await export.export()
    guard export.status == .completed else {
      try? FileManager.default.removeItem(at: dst)
      throw Failure(errorDescription: export.error?.localizedDescription ?? "export \(export.status.rawValue)")
    }
    return true
  }
}
