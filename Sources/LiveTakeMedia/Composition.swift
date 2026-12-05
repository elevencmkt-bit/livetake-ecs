import AVFoundation
import CoreGraphics
import Foundation
import LiveTakeCore

/// Turns a montage into an AVFoundation composition. Nothing is rendered: the preview plays
/// the original files with the cuts and the 9:16 framing applied on the fly, so every edit
/// shows up immediately. The same composition is used for the final export.
public enum CompositionBuilder {
    public static let exportSize = CGSize(width: 1080, height: 1920)
    public static let previewSize = CGSize(width: 540, height: 960)

    public struct Result {
        public let composition: AVMutableComposition
        public let videoComposition: AVMutableVideoComposition
        public let audioMix: AVMutableAudioMix?

        public func playerItem() -> AVPlayerItem {
            let item = AVPlayerItem(asset: composition)
            item.videoComposition = videoComposition
            item.audioMix = audioMix
            return item
        }
    }

    struct Source {
        /// Kept alive on purpose: a track only holds a weak reference to its asset, and
        /// inserting from a track whose asset is gone fails (-11800 / -12780).
        let asset: AVURLAsset
        let track: AVAssetTrack
        let size: CGSize
        let transform: CGAffineTransform
    }

    public static func build(montage: Montage, clips: [String: URL], music: URL?,
                             renderSize: CGSize, frameRate: Int32 = 30) async throws -> Result {
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw LiveTakeError.exportFailed("could not create the video track")
        }
        var sources: [String: Source] = [:]
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        var cursor = CMTime.zero
        let ts: CMTimeScale = 600

        for shot in montage.shots {
            guard let url = clips[shot.clipID] else { continue }
            if sources[shot.clipID] == nil {
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw LiveTakeError.noVideo(url) }
                let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
                sources[shot.clipID] = Source(asset: asset, track: track, size: size, transform: transform)
            }
            let src = sources[shot.clipID]!
            let range = CMTimeRange(start: CMTime(seconds: shot.sourceStart, preferredTimescale: ts),
                                    duration: CMTime(seconds: shot.duration, preferredTimescale: ts))
            try videoTrack.insertTimeRange(range, of: src.track, at: cursor)
            layer.setTransform(fillTransform(source: src.size, preferred: src.transform, render: renderSize, cropX: shot.cropX),
                               at: cursor)
            cursor = cursor + range.duration
        }

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: cursor)
        instruction.layerInstructions = [layer]
        instruction.backgroundColor = CGColor(gray: 0, alpha: 1)

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: frameRate)
        videoComposition.instructions = [instruction]

        var audioMix: AVMutableAudioMix?
        if let music, cursor > .zero {
            let asset = AVURLAsset(url: music)
            if let src = try await asset.loadTracks(withMediaType: .audio).first,
               let audioTrack = composition.addMutableTrack(withMediaType: .audio,
                                                            preferredTrackID: kCMPersistentTrackID_Invalid) {
                let musicDuration = try await asset.load(.duration)
                let start = CMTime(seconds: montage.musicStart, preferredTimescale: ts)
                let available = CMTimeSubtract(musicDuration, start)
                let length = CMTimeMinimum(cursor, available)
                if length > .zero {
                    try audioTrack.insertTimeRange(CMTimeRange(start: start, duration: length), of: src, at: .zero)
                    let params = AVMutableAudioMixInputParameters(track: audioTrack)
                    let fade = CMTimeMinimum(CMTime(seconds: 0.6, preferredTimescale: ts), length)
                    params.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0,
                                         timeRange: CMTimeRange(start: CMTimeSubtract(length, fade), duration: fade))
                    let mix = AVMutableAudioMix()
                    mix.inputParameters = [params]
                    audioMix = mix
                }
            }
        }
        return Result(composition: composition, videoComposition: videoComposition, audioMix: audioMix)
    }

    /// Scales the (usually 16:9) source to fill the 9:16 frame and slides it horizontally:
    /// cropX 0 shows the left edge, 0.5 the centre, 1 the right edge.
    public static func fillTransform(source: CGSize, preferred: CGAffineTransform, render: CGSize,
                                     cropX: Double) -> CGAffineTransform {
        let rect = CGRect(origin: .zero, size: source).applying(preferred)
        let w = abs(rect.width), h = abs(rect.height)
        guard w > 0, h > 0 else { return .identity }
        let scale = max(render.width / w, render.height / h)
        let tx = -(w * scale - render.width) * CGFloat(min(1, max(0, cropX)))
        let ty = -(h * scale - render.height) / 2
        return preferred
            .concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: tx, y: ty))
    }
}

public enum Exporter {
    /// Final file: 1080×1920, H.264 High (16 Mb/s), AAC 192 kb/s stereo, .mp4.
    /// Reader → writer, so the codec and quality are explicit (no preset guessing).
    public static func export(montage: Montage, clips: [String: URL], music: URL?, to output: URL,
                              progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let size = CompositionBuilder.exportSize
        let built = try await CompositionBuilder.build(montage: montage, clips: clips, music: music, renderSize: size)
        let composition = built.composition
        let total = max(0.001, composition.duration.seconds)
        try? FileManager.default.removeItem(at: output)

        let reader = try AVAssetReader(asset: composition)
        let videoTracks = composition.tracks(withMediaType: .video)
        let videoOut = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        videoOut.videoComposition = built.videoComposition
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else { throw LiveTakeError.exportFailed("cannot read the edit") }
        reader.add(videoOut)

        var audioOut: AVAssetReaderAudioMixOutput?
        let audioTracks = composition.tracks(withMediaType: .audio)
        if !audioTracks.isEmpty {
            let out = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            out.audioMix = built.audioMix
            if reader.canAdd(out) { reader.add(out); audioOut = out }
        }

        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 16_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 60,
            ] as [String: Any],
        ])
        videoIn.expectsMediaDataInRealTime = false
        writer.add(videoIn)
        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000,
            ])
            a.expectsMediaDataInRealTime = false
            writer.add(a)
            audioIn = a
        }

        guard reader.startReading() else {
            throw LiveTakeError.exportFailed(reader.error?.localizedDescription ?? "reader")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw LiveTakeError.exportFailed(writer.error?.localizedDescription ?? "writer")
        }
        writer.startSession(atSourceTime: .zero)

        let box = ProgressBox(total: total, report: progress)
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await pump(videoOut, into: videoIn, queue: "livetake.export.video", progress: box) }
            if let audioOut, let audioIn {
                group.addTask { await pump(audioOut, into: audioIn, queue: "livetake.export.audio", progress: nil) }
            }
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw LiveTakeError.exportFailed(reader.error?.localizedDescription ?? "reading failed")
        }
        await writer.finishWriting()
        if writer.status != .completed {
            throw LiveTakeError.exportFailed(writer.error?.localizedDescription ?? "writing failed")
        }
        progress?(1)
    }

    final class ProgressBox: @unchecked Sendable {
        let total: Double
        let report: (@Sendable (Double) -> Void)?
        private var last = 0.0
        init(total: Double, report: (@Sendable (Double) -> Void)?) { self.total = total; self.report = report }
        func update(_ t: Double) {
            let p = min(0.99, max(0, t / total))
            if p - last >= 0.01 { last = p; report?(p) }
        }
    }

    private static func pump(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput, queue: String,
                             progress: ProgressBox?) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let q = DispatchQueue(label: queue, qos: .utility)
            var finished = false
            input.requestMediaDataWhenReady(on: q) {
                guard !finished else { return }
                while input.isReadyForMoreMediaData {
                    if let buffer = output.copyNextSampleBuffer() {
                        progress?.update(CMSampleBufferGetPresentationTimeStamp(buffer).seconds)
                        if !input.append(buffer) {
                            finished = true
                            input.markAsFinished()
                            done.resume()
                            return
                        }
                    } else {
                        finished = true
                        input.markAsFinished()
                        done.resume()
                        return
                    }
                }
            }
        }
    }
}
