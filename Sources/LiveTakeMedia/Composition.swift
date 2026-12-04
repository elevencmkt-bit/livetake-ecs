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
                sources[shot.clipID] = Source(track: track, size: size, transform: transform)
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
    /// Final file: 1080×1920, H.264, AAC, .mp4.
    public static func export(montage: Montage, clips: [String: URL], music: URL?, to output: URL,
                              progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let built = try await CompositionBuilder.build(montage: montage, clips: clips, music: music,
                                                       renderSize: CompositionBuilder.exportSize)
        guard let session = AVAssetExportSession(asset: built.composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw LiveTakeError.exportFailed("this Mac cannot export the video")
        }
        session.videoComposition = built.videoComposition
        session.audioMix = built.audioMix
        session.outputURL = output
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        try? FileManager.default.removeItem(at: output)

        let ticker = Task {
            while !Task.isCancelled {
                progress?(Double(session.progress))
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { c.resume() }
        }
        ticker.cancel()
        if session.status != .completed {
            throw LiveTakeError.exportFailed(session.error?.localizedDescription ?? "status \(session.status.rawValue)")
        }
        progress?(1)
    }
}
