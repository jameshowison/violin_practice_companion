import AVFoundation
import Flutter

/// The app's own native media helpers, on `violin_practice_companion/media_tools`
/// (lib/services/media_tools.dart): `shrinkVideo`, `encodeAac` and
/// `levelAudio`. They once
/// shared the decoder's channel and file; the decoder is a library now
/// (packages/audio_decoder) and these write files in the app's own formats,
/// so they stay here.
///
/// Registered by hand from `AppDelegate`.
public class MediaToolsPlugin: NSObject, FlutterPlugin {
  private static let channelName = "violin_practice_companion/media_tools"

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName, binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(MediaToolsPlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "shrinkVideo":
      handleShrinkVideo(call, result: result)
    case "encodeAac":
      handleEncodeAac(call, result: result)
    case "levelAudio":
      handleLevelAudio(call, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

// MARK: - Shrinking imported video

/// Re-encodes an imported video's picture at a size it is actually shown at,
/// copying its audio across untouched. See `lib/services/video_shrinker_io.dart`.
///
/// Imported phone videos arrive at 1080p and 8-12 Mbps; the app shows them in
/// a toolbar-height strip or a floating window a few hundred points wide, and
/// they are most of what a piece's share bundle and the device's storage hold.
///
/// The audio is passed through (no decode, no re-encode) on purpose: it is
/// what the score-to-audio alignment was computed from and what plays, so
/// copying it leaves the cached anchors exactly right and the sound exactly as
/// it was. Re-encoding it would add a lossy generation and an encoder delay
/// that shifts every anchor by tens of milliseconds.
extension MediaToolsPlugin {
  fileprivate struct ShrinkError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }

  fileprivate func handleShrinkVideo(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let arguments = call.arguments as? [String: Any],
      let source = arguments["source"] as? String,
      let destination = arguments["destination"] as? String
    else {
      result(FlutterError(code: "bad_args", message: "source and destination are required", details: nil))
      return
    }
    let shortSide = (arguments["shortSide"] as? Int) ?? 720
    let bitrate = (arguments["bitrate"] as? Int) ?? 2_000_000

    // Minutes of encoding for a long video: well off the UI thread, and at a
    // priority below the decode a waiting user is watching a spinner for.
    DispatchQueue.global(qos: .utility).async {
      do {
        let outcome = try MediaToolsPlugin.shrinkVideo(
          source: source, destination: destination, shortSide: shortSide, bitrate: bitrate)
        DispatchQueue.main.async { result(outcome) }
      } catch {
        try? FileManager.default.removeItem(atPath: destination)
        DispatchQueue.main.async {
          result(FlutterError(code: "shrink_failed", message: error.localizedDescription, details: source))
        }
      }
    }
  }

  /// Returns `["skipped": reason]` when there is nothing worth doing, else
  /// `["width", "height", "codec", "bytes"]` of the new file.
  static func shrinkVideo(
    source: String, destination: String, shortSide: Int, bitrate: Int
  ) throws -> [String: Any] {
    let asset = AVURLAsset(
      url: URL(fileURLWithPath: source),
      options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    guard let video = asset.tracks(withMediaType: .video).first else {
      return ["skipped": "no video track"]
    }
    let audio = asset.tracks(withMediaType: .audio).first

    // naturalSize is the encoded frame, before the rotation in
    // preferredTransform — which is carried over as-is below, so the
    // arithmetic stays in encoded orientation.
    let width = abs(video.naturalSize.width)
    let height = abs(video.naturalSize.height)
    let shortest = min(width, height)
    if shortest <= 0 { return ["skipped": "video has no size"] }
    let scale = min(1, CGFloat(shortSide) / shortest)
    if scale >= 1 && video.estimatedDataRate <= Float(bitrate) * 1.5 {
      return ["skipped": "already small"]
    }
    let even = { (v: CGFloat) -> Int in max(2, Int((v / 2).rounded()) * 2) }
    let outWidth = even(width * scale)
    let outHeight = even(height * scale)

    try? FileManager.default.removeItem(atPath: destination)
    let writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: destination), fileType: .mp4)
    let frameRate = video.nominalFrameRate > 0 ? video.nominalFrameRate : 30

    func videoSettings(_ codec: AVVideoCodecType) -> [String: Any] {
      [
        AVVideoCodecKey: codec,
        AVVideoWidthKey: outWidth,
        AVVideoHeightKey: outHeight,
        AVVideoCompressionPropertiesKey: [
          AVVideoAverageBitRateKey: bitrate,
          AVVideoExpectedSourceFrameRateKey: frameRate,
          // A keyframe every second. The overlay corrects drift by seeking,
          // and a seek lands on the keyframe before it, so a long GOP makes
          // every correction slow and visibly wrong for a moment.
          AVVideoMaxKeyFrameIntervalDurationKey: 1,
        ] as [String: Any],
      ]
    }
    // HEVC halves the bytes for the same picture; H.264 where the encoder
    // isn't there (older simulators, some Macs).
    var codec = AVVideoCodecType.hevc
    if !writer.canApply(outputSettings: videoSettings(codec), forMediaType: .video) {
      codec = .h264
    }
    let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings(codec))
    videoInput.transform = video.preferredTransform
    videoInput.expectsMediaDataInRealTime = false
    guard writer.canAdd(videoInput) else { throw ShrinkError("The video encoder refused the settings.") }
    writer.add(videoInput)

    var audioInput: AVAssetWriterInput?
    if let audio = audio {
      // swiftlint:disable:next force_cast
      let hint = audio.formatDescriptions.first.map { $0 as! CMFormatDescription }
      let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
      input.expectsMediaDataInRealTime = false
      // e.g. uncompressed PCM in a .mov, which an mp4 cannot hold. Copying is
      // the only acceptable way to carry the audio (see the type comment),
      // so such a file is left as it is.
      guard writer.canAdd(input) else { return ["skipped": "audio can't be copied into mp4"] }
      writer.add(input)
      audioInput = input
    }

    let reader = try AVAssetReader(asset: asset)
    // The decoder scales to the output size, so the encoder is handed frames
    // that already fit.
    let videoOutput = AVAssetReaderTrackOutput(
      track: video,
      outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferWidthKey as String: outWidth,
        kCVPixelBufferHeightKey as String: outHeight,
      ])
    videoOutput.alwaysCopiesSampleData = false
    reader.add(videoOutput)
    var audioOutput: AVAssetReaderTrackOutput?
    if let audio = audio {
      let output = AVAssetReaderTrackOutput(track: audio, outputSettings: nil)
      output.alwaysCopiesSampleData = false
      reader.add(output)
      audioOutput = output
    }

    guard reader.startReading() else {
      throw ShrinkError(reader.error?.localizedDescription ?? "AVAssetReader refused to start.")
    }
    guard writer.startWriting() else {
      reader.cancelReading()
      throw ShrinkError(writer.error?.localizedDescription ?? "AVAssetWriter refused to start.")
    }
    writer.startSession(atSourceTime: .zero)

    let group = DispatchGroup()
    func pump(_ input: AVAssetWriterInput, _ output: AVAssetReaderOutput, _ label: String) {
      group.enter()
      var finished = false
      input.requestMediaDataWhenReady(on: DispatchQueue(label: label)) {
        while !finished && input.isReadyForMoreMediaData {
          if let buffer = output.copyNextSampleBuffer(), input.append(buffer) {
            continue
          }
          finished = true
          input.markAsFinished()
          group.leave()
        }
      }
    }
    pump(videoInput, videoOutput, "shrink.video")
    if let audioInput = audioInput, let audioOutput = audioOutput {
      pump(audioInput, audioOutput, "shrink.audio")
    }
    group.wait()

    if reader.status == .failed || writer.status == .failed {
      reader.cancelReading()
      writer.cancelWriting()
      throw ShrinkError(
        (writer.error ?? reader.error)?.localizedDescription ?? "Re-encoding failed part-way through.")
    }
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else {
      throw ShrinkError(writer.error?.localizedDescription ?? "The new file could not be finished.")
    }

    // A copy that is shorter than its source has lost the end of the
    // performance; refuse it rather than replace the original with it.
    let check = AVURLAsset(
      url: URL(fileURLWithPath: destination),
      options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let lost = abs(check.duration.seconds - asset.duration.seconds)
    if lost > 0.1 {
      throw ShrinkError(String(format: "The new file is %.2fs off the original's length.", lost))
    }
    if audio != nil && check.tracks(withMediaType: .audio).isEmpty {
      throw ShrinkError("The new file lost its audio track.")
    }
    let attributes = try? FileManager.default.attributesOfItem(atPath: destination)
    let bytes = (attributes?[.size] as? NSNumber)?.intValue ?? 0
    return [
      "width": outWidth, "height": outHeight,
      "codec": codec == .hevc ? "hevc" : "h264", "bytes": bytes,
    ]
  }
}

// MARK: - encodeAac

/// The rendered score (lib/services/rendered_score_cache_io.dart): a WAV the
/// Dart side rendered, re-encoded as the app's own recordings are — AAC, mono,
/// 44.1 kHz, 64 kbps, in an MPEG-4 container — so it plays down the same path.
/// AVAudioFile (ExtAudioFile underneath, as `afconvert` uses) records the
/// encoder's 2112 priming frames in the file, so AVPlayer and the decoder skip
/// them and every rendered sample keeps its time.
extension MediaToolsPlugin {
  fileprivate func handleEncodeAac(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let arguments = call.arguments as? [String: Any],
      let input = arguments["input"] as? String,
      let output = arguments["output"] as? String
    else {
      result(FlutterError(code: "bad_args", message: "input and output are required", details: nil))
      return
    }
    let bitRate = arguments["bitRate"] as? Int ?? 64000
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        try MediaToolsPlugin.encodeAac(input: input, output: output, bitRate: bitRate)
        DispatchQueue.main.async { result(nil) }
      } catch {
        try? FileManager.default.removeItem(atPath: output)
        DispatchQueue.main.async {
          result(FlutterError(
            code: "encode_failed", message: error.localizedDescription, details: input))
        }
      }
    }
  }

  /// Written by AVAssetWriter as an .mp4, as the app's recordings are, not
  /// by AVAudioFile: AVAudioFile's .m4a carries the encoder's priming as
  /// iTunes gapless metadata (`udta`/iTunSMPB) with no edit list, where
  /// AVAssetWriter's .mp4 has a standard edit list (`edts`/`elst`). It was
  /// first suspected of the AirPlay loop stall, which turned out to be the
  /// seek of an ended item (VideoTransportPlugin.swift, `seekFresh`) and hit
  /// recordings too; kept so a generated file is structured like a recorded
  /// one.
  fileprivate static func encodeAac(input: String, output: String, bitRate: Int) throws {
    let outURL = URL(fileURLWithPath: output)
    try? FileManager.default.removeItem(at: outURL)
    let asset = AVURLAsset(url: URL(fileURLWithPath: input))
    guard let track = asset.tracks(withMediaType: .audio).first,
      let desc = track.formatDescriptions.first,
      let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(
        desc as! CMAudioFormatDescription)?.pointee
    else {
      throw NSError(domain: "encodeAac", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "no audio track in \(input)"])
    }
    let reader = try AVAssetReader(asset: asset)
    let pcm = AVAssetReaderTrackOutput(
      track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
    reader.add(pcm)
    // .mp4, not .m4a: with .m4a, AVAssetWriter too writes the iTunes metadata
    // and no edit list.
    let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
    let aac = AVAssetWriterInput(mediaType: .audio, outputSettings: [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: asbd.mSampleRate,
      AVNumberOfChannelsKey: asbd.mChannelsPerFrame,
      AVEncoderBitRateKey: bitRate,
    ])
    aac.expectsMediaDataInRealTime = false
    writer.add(aac)
    guard reader.startReading(), writer.startWriting() else {
      throw reader.error ?? writer.error ?? NSError(domain: "encodeAac", code: 2)
    }
    writer.startSession(atSourceTime: .zero)

    let fed = DispatchSemaphore(value: 0)
    var finished = false
    aac.requestMediaDataWhenReady(on: DispatchQueue(label: "encodeAac")) {
      while !finished && aac.isReadyForMoreMediaData {
        if let buffer = pcm.copyNextSampleBuffer(), aac.append(buffer) { continue }
        finished = true
        aac.markAsFinished()
        fed.signal()
      }
    }
    fed.wait()
    let written = DispatchSemaphore(value: 0)
    writer.finishWriting { written.signal() }
    written.wait()
    if reader.status == .failed { throw reader.error ?? NSError(domain: "encodeAac", code: 3) }
    if writer.status != .completed {
      throw writer.error ?? NSError(domain: "encodeAac", code: 4)
    }
  }
}

// MARK: - levelAudio

/// Writes a copy of a recording with its sound turned up or down by `gainDb`,
/// for `lib/services/loudness_normalizer_io.dart`, which measured it: every
/// recording is brought to one loudness, the rendered score's, so switching
/// between them keeps the volume. The work is `AudioLeveling.levelAudio`.
extension MediaToolsPlugin {
  fileprivate func handleLevelAudio(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let arguments = call.arguments as? [String: Any],
      let source = arguments["source"] as? String,
      let destination = arguments["destination"] as? String,
      let gainDb = arguments["gainDb"] as? Double
    else {
      result(FlutterError(
        code: "bad_args", message: "source, destination and gainDb are required", details: nil))
      return
    }
    let ceilingDb = (arguments["ceilingDb"] as? Double) ?? PeakLimiter.defaultCeilingDb
    let bitRatePerChannel = (arguments["bitRatePerChannel"] as? Int) ?? 80_000
    // How far ahead to move the sound, as the caller measured it on a first
    // copy (`advanceFrames` at `advanceRate` Hz). 0 here so far: this
    // pipeline keeps the timing to the sample; Android's needed it.
    let advanceFrames = (arguments["advanceFrames"] as? NSNumber)?.doubleValue ?? 0
    let advanceRate = (arguments["advanceRate"] as? NSNumber)?.doubleValue ?? 0
    DispatchQueue.global(qos: .utility).async {
      do {
        let outcome = try AudioLeveling.levelAudio(
          source: source, destination: destination, gainDb: gainDb, ceilingDb: ceilingDb,
          advanceFrames: advanceFrames, advanceRate: advanceRate,
          bitRatePerChannel: bitRatePerChannel)
        DispatchQueue.main.async { result(outcome) }
      } catch {
        try? FileManager.default.removeItem(atPath: destination)
        DispatchQueue.main.async {
          result(FlutterError(code: "level_failed", message: error.localizedDescription, details: source))
        }
      }
    }
  }
}

// MARK: - levelAudio core (no Flutter below this line: a Mac harness builds it alone)

/// The audio is decoded, scaled, run through a [PeakLimiter] and re-encoded
/// as AAC at the source's own rate (48 kHz at most) and channel count (stereo
/// at most); a picture is copied across untouched, as `shrinkVideo` copies
/// sound. Written by AVAssetWriter as an MPEG-4 file whose encoder priming is
/// in an edit list, like a recording and the rendered score (see
/// `encodeAac`), so the decoded sound keeps its time and the cached alignment
/// stays right. The limiter gives back exactly the frames it was given, each
/// in its own place, so it moves nothing either.
enum AudioLeveling {
  struct LevelError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }

  /// Returns `["bytes", "clipped", "limitedDb"]`: the new file's size, how
  /// many samples still had to be clamped at full scale (none, normally),
  /// and the most the limiter turned any moment down.
  static func levelAudio(
    source: String, destination: String, gainDb: Double, ceilingDb: Double,
    advanceFrames: Double = 0, advanceRate: Double = 0, bitRatePerChannel: Int
  ) throws -> [String: Any] {
    let asset = AVURLAsset(
      url: URL(fileURLWithPath: source),
      options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    guard let audio = asset.tracks(withMediaType: .audio).first,
      let desc = audio.formatDescriptions.first,
      let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(
        desc as! CMAudioFormatDescription)?.pointee
    else { throw LevelError("The file has no audio track.") }
    let video = asset.tracks(withMediaType: .video).first

    let rate = min(asbd.mSampleRate, 48_000)
    let channels = Int(min(max(asbd.mChannelsPerFrame, 1), 2))
    var layout = AudioChannelLayout()
    layout.mChannelLayoutTag =
      channels == 2 ? kAudioChannelLayoutTag_Stereo : kAudioChannelLayoutTag_Mono
    let layoutData = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)

    let outURL = URL(fileURLWithPath: destination)
    try? FileManager.default.removeItem(at: outURL)
    let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)

    var videoInput: AVAssetWriterInput?
    if let video = video {
      // swiftlint:disable:next force_cast
      let hint = video.formatDescriptions.first.map { $0 as! CMFormatDescription }
      let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: hint)
      input.transform = video.preferredTransform
      input.expectsMediaDataInRealTime = false
      guard writer.canAdd(input) else { throw LevelError("The picture can't be copied into mp4.") }
      writer.add(input)
      videoInput = input
    }
    let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: rate,
      AVNumberOfChannelsKey: channels,
      AVChannelLayoutKey: layoutData,
      AVEncoderBitRateKey: bitRatePerChannel * channels,
    ])
    audioInput.expectsMediaDataInRealTime = false
    guard writer.canAdd(audioInput) else { throw LevelError("The AAC encoder refused the settings.") }
    writer.add(audioInput)

    let reader = try AVAssetReader(asset: asset)
    // Float, interleaved, at the output's rate and channel count, so the
    // limiter reads plain frames and the encoder converts nothing.
    let audioOutput = AVAssetReaderTrackOutput(track: audio, outputSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVLinearPCMIsFloatKey: true,
      AVLinearPCMBitDepthKey: 32,
      AVLinearPCMIsNonInterleaved: false,
      AVLinearPCMIsBigEndianKey: false,
      AVSampleRateKey: rate,
      AVNumberOfChannelsKey: channels,
      AVChannelLayoutKey: layoutData,
    ])
    // Each buffer is then a copy of our own, so it can be written over.
    audioOutput.alwaysCopiesSampleData = true
    reader.add(audioOutput)
    var videoOutput: AVAssetReaderTrackOutput?
    if let video = video {
      let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
      output.alwaysCopiesSampleData = false
      reader.add(output)
      videoOutput = output
    }

    guard reader.startReading() else {
      throw LevelError(reader.error?.localizedDescription ?? "AVAssetReader refused to start.")
    }
    guard writer.startWriting() else {
      reader.cancelReading()
      throw LevelError(writer.error?.localizedDescription ?? "AVAssetWriter refused to start.")
    }
    writer.startSession(atSourceTime: .zero)

    let limiter = PeakLimiter(
      channels: channels, sampleRate: rate, gainDb: gainDb, ceilingDb: ceilingDb,
      advance: advanceRate > 0 ? Int((advanceFrames * rate / advanceRate).rounded()) : 0)
    var failure: String?

    // The limiter hands each frame back a few milliseconds after it took it
    // (it looks ahead), so a buffer is sent on only once its last frame has
    // come back: decoded buffers wait in `pending`, are written over in
    // order with what comes back, and move to `filled` when full.
    var pending: [(buffer: CMSampleBuffer, samples: UnsafeMutablePointer<Float>, count: Int)] = []
    var pendingFill = 0
    var filled: [CMSampleBuffer] = []
    var produced: [Float] = []
    func settleFull() {
      while let first = pending.first, pendingFill == first.count {
        filled.append(first.buffer)
        pending.removeFirst()
        pendingFill = 0
      }
    }
    func place(_ out: [Float]) {
      var k = 0
      while k < out.count {
        settleFull()
        guard let first = pending.first else {
          failure = "The limiter gave back more sound than it was given."
          return
        }
        let n = min(first.count - pendingFill, out.count - k)
        out.withUnsafeBufferPointer { src in
          (first.samples + pendingFill).update(from: src.baseAddress! + k, count: n)
        }
        pendingFill += n
        k += n
      }
      settleFull()
    }
    /// The buffer's floats, if they can be reached in one piece.
    func samples(of buffer: CMSampleBuffer) -> (UnsafeMutablePointer<Float>, Int)? {
      guard let block = CMSampleBufferGetDataBuffer(buffer) else { return nil }
      let length = CMBlockBufferGetDataLength(block)
      guard CMBlockBufferIsRangeContiguous(block, atOffset: 0, length: length) else { return nil }
      var pointer: UnsafeMutablePointer<Int8>?
      guard CMBlockBufferGetDataPointer(
          block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil,
          dataPointerOut: &pointer) == kCMBlockBufferNoErr,
        let bytes = pointer
      else { return nil }
      let count = length / MemoryLayout<Float>.size
      let floats = UnsafeMutableRawPointer(bytes).bindMemory(to: Float.self, capacity: count)
      return (floats, count)
    }

    let group = DispatchGroup()
    group.enter()
    var audioDone = false
    var readAll = false
    audioInput.requestMediaDataWhenReady(on: DispatchQueue(label: "level.audio")) {
      while !audioDone && audioInput.isReadyForMoreMediaData {
        if failure == nil {
          if !filled.isEmpty {
            if audioInput.append(filled.removeFirst()) { continue }
          } else if !readAll {
            if let buffer = audioOutput.copyNextSampleBuffer() {
              if let (floats, count) = samples(of: buffer), count % channels == 0 {
                pending.append((buffer, floats, count))
                produced.removeAll(keepingCapacity: true)
                limiter.process(floats, frames: count / channels, into: &produced)
                place(produced)
              } else {
                failure = "The decoded sound couldn't be read."
              }
            } else {
              readAll = true
              produced.removeAll(keepingCapacity: true)
              limiter.finish(into: &produced)
              place(produced)
              if !pending.isEmpty && failure == nil {
                failure = "The limiter gave back less sound than it was given."
              }
            }
            continue
          }
        }
        audioDone = true
        audioInput.markAsFinished()
        group.leave()
      }
    }
    if let videoInput = videoInput, let videoOutput = videoOutput {
      group.enter()
      var videoDone = false
      videoInput.requestMediaDataWhenReady(on: DispatchQueue(label: "level.video")) {
        while !videoDone && videoInput.isReadyForMoreMediaData {
          if let buffer = videoOutput.copyNextSampleBuffer(), videoInput.append(buffer) {
            continue
          }
          videoDone = true
          videoInput.markAsFinished()
          group.leave()
        }
      }
    }
    group.wait()

    if failure != nil || reader.status == .failed || writer.status == .failed {
      reader.cancelReading()
      writer.cancelWriting()
      throw LevelError(
        failure
          ?? (writer.error ?? reader.error)?.localizedDescription
          ?? "Re-encoding failed part-way through.")
    }
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else {
      throw LevelError(writer.error?.localizedDescription ?? "The new file could not be finished.")
    }

    // As for a shrink: a copy shorter than its source has lost the end.
    let check = AVURLAsset(
      url: outURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let lost = abs(check.duration.seconds - asset.duration.seconds)
    if lost > 0.1 {
      throw LevelError(String(format: "The new file is %.2fs off the original's length.", lost))
    }
    if video != nil && check.tracks(withMediaType: .video).isEmpty {
      throw LevelError("The new file lost its picture.")
    }
    let attributes = try? FileManager.default.attributesOfItem(atPath: destination)
    let bytes = (attributes?[.size] as? NSNumber)?.intValue ?? 0
    return ["bytes": bytes, "clipped": limiter.clipped, "limitedDb": limiter.maxReductionDb]
  }
}

/// Applies a gain, then holds every sample under a ceiling by turning the
/// sound down smoothly just before each peak and back up after it: what lets
/// a quiet recording with a few sharp peaks (a bumped microphone) be brought
/// up to the target loudness. `PeakLimiter` in
/// `android/.../AudioLeveler.kt` is the same algorithm, line for line; change
/// both together.
///
/// For each frame, the gain it needs is ceiling / (gain × its largest
/// channel), or 1. The limiter takes the least of that over the next
/// `lookahead` frames (5 ms), averages that over the same span, so a dip
/// becomes a straight ramp down that reaches its depth on the peak, and lets
/// it recover no faster than an 80 ms release. The channels move together, so
/// the stereo picture stays put.
///
/// Looking ahead means a frame comes back `lookahead − 1` frames after it went
/// in; `finish` returns the last ones. The caller writes them back in order,
/// so every frame keeps its place and the timing is unchanged. With no peak
/// over the ceiling the gain stays exactly 1, and the output is the plain
/// gain, sample for sample.
///
/// `advance` moves the sound that many frames earlier, for an encoder that
/// delays it: the first `advance` frames are dropped, and `finish` ends with
/// as many frames of silence, so the count still matches the input's.
final class PeakLimiter {
  /// Leaves room for the AAC encoder, which can overshoot a sample peak.
  static let defaultCeilingDb = -1.0
  static let lookaheadSeconds = 0.005
  static let releaseSeconds = 0.08

  let channels: Int
  private let gain: Double
  private let ceiling: Double
  private let lookahead: Int
  private let release: Double
  private let advance: Int

  /// The last `lookahead` input frames, by frame index modulo `lookahead`.
  private var frames: [Float]
  /// The windowed minima, likewise, and their running sum.
  private var minima: [Double]
  private var minimaSum: Double
  /// A monotonic queue of (frame, needed gain) for the sliding minimum.
  private var queueFrame: [Int]
  private var queueGain: [Double]
  private var queueHead = 0
  private var queueCount = 0
  private var envelope = 1.0
  private var taken = 0
  private var lowest = 1.0

  /// Samples clamped at full scale after limiting; 0 unless the ceiling is above it.
  private(set) var clipped = 0

  init(channels: Int, sampleRate: Double, gainDb: Double, ceilingDb: Double, advance: Int = 0) {
    self.channels = channels
    self.advance = max(0, advance)
    gain = pow(10, gainDb / 20)
    ceiling = pow(10, ceilingDb / 20)
    lookahead = max(1, Int((sampleRate * PeakLimiter.lookaheadSeconds).rounded()))
    release = 1 - exp(-1 / (sampleRate * PeakLimiter.releaseSeconds))
    frames = [Float](repeating: 0, count: lookahead * channels)
    minima = [Double](repeating: 1, count: lookahead)
    minimaSum = Double(lookahead)
    queueFrame = [Int](repeating: 0, count: lookahead + 1)
    queueGain = [Double](repeating: 0, count: lookahead + 1)
  }

  /// The most any moment was turned down, in dB (0 if none was).
  var maxReductionDb: Double { -20 * log10(lowest) }

  /// Takes `count` interleaved frames from `input`, and appends to `output`
  /// the frames that are ready.
  func process(_ input: UnsafePointer<Float>, frames count: Int, into output: inout [Float]) {
    for f in 0..<count {
      step(input + f * channels, into: &output)
    }
  }

  /// Appends the frames still held back: call once, after the last `process`.
  func finish(into output: inout [Float]) {
    let silence = [Float](repeating: 0, count: channels)
    silence.withUnsafeBufferPointer { zero in
      for _ in 0..<(lookahead - 1) {
        step(zero.baseAddress!, into: &output)
      }
    }
    let dropped = min(advance, taken - (lookahead - 1))
    output.append(contentsOf: [Float](repeating: 0, count: dropped * channels))
  }

  private func step(_ frame: UnsafePointer<Float>, into output: inout [Float]) {
    let n = taken
    taken += 1
    let slot = n % lookahead
    var peak = 0.0
    for c in 0..<channels {
      let v = frame[c]
      frames[slot * channels + c] = v
      peak = max(peak, Double(abs(v)))
    }
    let loud = peak * gain
    let needed = loud > ceiling ? ceiling / loud : 1.0

    // The least needed gain over the last `lookahead` frames.
    while queueCount > 0 {
      let back = (queueHead + queueCount - 1) % queueGain.count
      if queueGain[back] < needed { break }
      queueCount -= 1
    }
    let tail = (queueHead + queueCount) % queueGain.count
    queueFrame[tail] = n
    queueGain[tail] = needed
    queueCount += 1
    while queueFrame[queueHead] <= n - lookahead {
      queueHead = (queueHead + 1) % queueGain.count
      queueCount -= 1
    }
    let windowMin = queueGain[queueHead]

    minimaSum += windowMin - minima[slot]
    minima[slot] = windowMin

    // Frame n − (lookahead − 1) has now seen every frame up to n.
    let out = n - (lookahead - 1)
    if out < 0 { return }
    let smoothed = minimaSum / Double(lookahead)
    envelope = min(smoothed, envelope + (1 - envelope) * release)
    if envelope < lowest { lowest = envelope }
    let g = gain * envelope
    if out < advance { return }
    let outSlot = out % lookahead
    for c in 0..<channels {
      var v = Double(frames[outSlot * channels + c]) * g
      if v > 1 {
        v = 1
        clipped += 1
      } else if v < -1 {
        v = -1
        clipped += 1
      }
      output.append(Float(v))
    }
  }
}
