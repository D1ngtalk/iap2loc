import AVKit
import AVFoundation
import UIKit

/// A silent live video source. AVKit owns the floating window's size and corner.
@MainActor
final class RefreshVideo: NSObject, AVPictureInPictureControllerDelegate,
                          AVPictureInPictureSampleBufferPlaybackDelegate {
    private let layer = AVSampleBufferDisplayLayer()
    private var controller: AVPictureInPictureController?
    private var previousAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var size = CGSize.zero
    private var lastPhase: LocationRefreshPhase?
    private var lastSecond: Int?
    private var started = false
    var active: Bool { controller?.isPictureInPictureActive == true }

    static func canvas(width: CGFloat) -> CGSize {
        let width = max(240, min(480, floor(width - 24)))
        return CGSize(width: width, height: ceil(width / 2.35))
    }

    static func remaining(_ state: LocationRefreshState, now: Date) -> Int? {
        guard state.phase == .countdown, let deadline = state.deadline else { return nil }
        return min(20, max(0, Int(ceil(deadline.timeIntervalSince(now)))))
    }

    func start(_ state: LocationRefreshState) async -> Bool {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })?.keyWindow else { return false }
        let audio = AVAudioSession.sharedInstance()
        previousAudio = (audio.category, audio.mode, audio.categoryOptions)
        do {
            try audio.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try audio.setActive(true)
        } catch {
            Log.warn("PiP audio: \(error.localizedDescription)")
            stop()
            return false
        }

        let safe = window.bounds.inset(by: window.safeAreaInsets)
        size = Self.canvas(width: safe.width)
        layer.frame = CGRect(x: safe.midX - size.width / 2, y: safe.minY + 6,
                             width: size.width, height: size.height)
        layer.cornerRadius = 26
        layer.masksToBounds = true
        layer.videoGravity = .resizeAspect
        window.layer.addSublayer(layer)
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer,
                                                                playbackDelegate: self)
        let pip = AVPictureInPictureController(contentSource: source)
        controller = pip
        pip.delegate = self
        pip.requiresLinearPlayback = true
        render(state)
        var requested = false
        for _ in 0..<60 {
            guard !Task.isCancelled, controller === pip else { return false }
            if started { return true }
            if !requested && pip.isPictureInPicturePossible {
                requested = true
                pip.startPictureInPicture()
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if !started { Log.warn("PiP startup timeout") }
        return started
    }

    func render(_ state: LocationRefreshState) {
        let now = Date()
        let second = Self.remaining(state, now: now)
        guard controller != nil else { return }
        if layer.status == .failed { layer.flush(); lastPhase = nil }
        guard lastPhase != state.phase || lastSecond != second,
              layer.isReadyForMoreMediaData,
              let sample = Self.frame(state, size: size, now: now) else { return }
        layer.enqueue(sample)
        lastPhase = state.phase
        lastSecond = second
    }

    func finish(_ state: LocationRefreshState) {
        guard active else { stop(); return }
        render(state)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            self?.stop()
        }
    }

    func stop() {
        controller?.delegate = nil
        controller?.stopPictureInPicture()
        controller = nil
        started = false
        layer.removeFromSuperlayer()
        layer.flushAndRemoveImage()
        if let (category, mode, options) = previousAudio {
            previousAudio = nil
            let audio = AVAudioSession.sharedInstance()
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(category, mode: mode, options: options)
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pip: AVPictureInPictureController) {
        let id = ObjectIdentifier(pip)
        Task { @MainActor [weak self] in
            guard let self, let current = self.controller, ObjectIdentifier(current) == id else { return }
            self.started = true
            // Keep the source attached while PiP owns playback.
            self.layer.frame.origin.y = -self.size.height - 10
            Log.info("PiP started")
        }
    }

    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        Log.warn("PiP: \(error.localizedDescription)")
        releasePlayer(ObjectIdentifier(pip))
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pip: AVPictureInPictureController) {
        releasePlayer(ObjectIdentifier(pip))
    }

    private nonisolated func releasePlayer(_ id: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, let current = self.controller, ObjectIdentifier(current) == id else { return }
            self.stop()
        }
    }

    // A live status feed has no seekable history.
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pip: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pip: AVPictureInPictureController) -> Bool { false }
    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController, setPlaying playing: Bool) {}
    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController, skipByInterval interval: CMTime,
                                                completion completionHandler: @escaping () -> Void) { completionHandler() }
}

extension RefreshVideo {
    static func frame(_ state: LocationRefreshState, size: CGSize, now: Date) -> CMSampleBuffer? {
        let width = Int(size.width * 2), height = Int(size.height * 2)
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess,
              let buffer, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 2, y: -2)
        UIGraphicsPushContext(context)
        draw(state, size: size, now: now)
        UIGraphicsPopContext()

        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer,
                                                           formatDescriptionOut: &format) == noErr,
              let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample else { return nil }
        if let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            list.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }

    private static func draw(_ state: LocationRefreshState, size: CGSize, now: Date) {
        UIColor.black.setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        let tint: UIColor
        switch state.phase {
        case .succeeded: tint = .systemGreen
        case .failed, .unavailable: tint = .systemRed
        default: tint = .systemOrange
        }
        let scale = size.width / 360
        func label(_ text: String, _ rect: CGRect, _ font: UIFont, _ color: UIColor, lines: Int = 1) {
            let label = UILabel()
            label.text = text
            label.textColor = color
            label.font = font
            label.numberOfLines = lines
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.72
            label.drawText(in: rect.applying(CGAffineTransform(scaleX: scale, y: scale)))
        }
        let icon = UIImage(systemName: "arrow.clockwise")?.withTintColor(tint, renderingMode: .alwaysOriginal)
        icon?.draw(in: CGRect(x: 19 * scale, y: 17 * scale, width: 18 * scale, height: 20 * scale))
        label("iap2loc", CGRect(x: 44, y: 12, width: 180, height: 30),
              .systemFont(ofSize: 19 * scale, weight: .semibold), tint)
        if let seconds = remaining(state, now: now) {
            label(String(format: "0:%02d", seconds), CGRect(x: 263, y: 10, width: 80, height: 34),
                  .monospacedDigitSystemFont(ofSize: 25 * scale, weight: .semibold), .white)
        }
        label(state.phase.title(), CGRect(x: 18, y: 44, width: 324, height: 32),
              .systemFont(ofSize: 22 * scale, weight: .semibold), .white)
        label(state.phase.detail(), CGRect(x: 18, y: 76, width: 324, height: 65),
              .systemFont(ofSize: 16 * scale), UIColor(white: 0.76, alpha: 1), lines: 3)
    }
}
