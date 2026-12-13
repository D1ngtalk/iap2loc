import AVKit
import AVFoundation
import UIKit

private final class VideoSurface: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var display: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

/// AVKit can report "possible" during the first frame, before it accepts a start.
/// Keep the existing source alive for one retry if there is no delegate response.
struct PiPStartupGate {
    private var firstFrame: TimeInterval?
    private var firstRequest: TimeInterval?
    private(set) var frames = 0
    private(set) var requests = 0

    mutating func enqueued(at now: TimeInterval) {
        if firstFrame == nil { firstFrame = now }
        frames += 1
    }

    mutating func shouldRequest(at now: TimeInterval, starting: Bool) -> Bool {
        guard !starting, requests < 2, let firstFrame, frames >= 3,
              now - firstFrame >= 0.15 else { return false }
        if let firstRequest {
            guard now - firstRequest >= 0.45 else { return false }
        } else {
            firstRequest = now
        }
        requests += 1
        return true
    }
}

/// A silent live video source. AVKit owns the floating window's size and corner.
@MainActor
final class RefreshVideo: NSObject, AVPictureInPictureControllerDelegate,
                          AVPictureInPictureSampleBufferPlaybackDelegate {
    private let surface = VideoSurface()
    private var layer: AVSampleBufferDisplayLayer { surface.display }
    private var controller: AVPictureInPictureController?
    private var previousAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var size = CGSize.zero
    private var possible: NSKeyValueObservation?
    private var startup: CheckedContinuation<Bool, Never>?
    private var timeout: Task<Void, Never>?
    private var gate = PiPStartupGate()
    private(set) var timedOut = false
    private var willStart = false
    private var latest = LocationRefreshState()
    var active: Bool { controller?.isPictureInPictureActive == true }

    static func canvas(width: CGFloat) -> CGSize {
        let width = max(240, min(480, floor(width - 24)))
        return CGSize(width: width, height: min(62, ceil(width / 6.3)))
    }

    static func remaining(_ state: LocationRefreshState, now: Date) -> Int? {
        guard state.phase == .countdown, let deadline = state.deadline else { return nil }
        return min(20, max(0, Int(ceil(deadline.timeIntervalSince(now)))))
    }

    private func attachPlayer() -> AVPictureInPictureController {
        var clock: CMTimebase?
        if CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(),
                                           timebaseOut: &clock) == noErr, let clock {
            CMTimebaseSetTime(clock, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(clock, rate: 1)
            layer.controlTimebase = clock
        }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer,
                                                                playbackDelegate: self)
        let pip = AVPictureInPictureController(contentSource: source)
        controller = pip
        pip.delegate = self
        pip.requiresLinearPlayback = true
        surface.isUserInteractionEnabled = false
        layer.videoGravity = .resizeAspect
        layer.cornerRadius = 20
        layer.masksToBounds = true
        return pip
    }

    static var activeWindow: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }?.keyWindow
    }

    func start(_ state: LocationRefreshState) async -> Bool {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let window = Self.activeWindow else {
            Log.warn("PiP unavailable: no supported player or active window")
            return false
        }
        let audio = AVAudioSession.sharedInstance()
        previousAudio = (audio.category, audio.mode, audio.categoryOptions)
        do {
            try audio.setCategory(.playback, mode: .moviePlayback)
            try audio.setActive(true)
        } catch {
            Log.warn("PiP audio: \(error.localizedDescription)")
            stop()
            return false
        }

        let safe = window.bounds.inset(by: window.safeAreaInsets)
        size = Self.canvas(width: safe.width)
        surface.frame = CGRect(x: safe.midX - size.width / 2, y: safe.minY + 6,
                             width: size.width, height: size.height)
        // Keep a real, attached, non-hidden source below the app's content.
        window.insertSubview(surface, at: 0)
        window.layoutIfNeeded()
        let pip = attachPlayer()
        render(state)
        CATransaction.flush()
        pip.invalidatePlaybackState()
        return await withCheckedContinuation { continuation in
            startup = continuation
            possible = pip.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.requestIfReady() }
            }
            timeout = Task { [weak self] in
                // Prime the decoder with advancing timestamps until AVKit takes over.
                for tick in 1...60 {
                    do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                    guard let self, self.startup != nil else { return }
                    self.render(self.latest)
                    self.requestIfReady()
                    if tick >= 30 && !self.willStart && !self.active { break }
                }
                guard let self else { return }
                if self.active { self.completeStartup(true); return }
                self.timedOut = true
                Log.warn("PiP timeout requests=\(self.gate.requests) frames=\(self.gate.frames) possible=\(self.controller?.isPictureInPicturePossible == true) willStart=\(self.willStart) status=\(self.layer.status.rawValue) error=\(String(describing: self.layer.error))")
                self.completeStartup(false)
            }
            requestIfReady()
        }
    }

    private func requestIfReady() {
        guard startup != nil, let controller, controller.isPictureInPicturePossible,
              surface.window?.windowScene?.activationState == .foregroundActive,
              layer.status == .rendering else { return }
        if #available(iOS 17.4, *), !layer.isReadyForDisplay { return }
        guard gate.shouldRequest(at: CACurrentMediaTime(), starting: willStart || active) else { return }
        Log.info("PiP start requested #\(gate.requests) frames=\(gate.frames)")
        controller.startPictureInPicture()
    }

    private func completeStartup(_ success: Bool) {
        possible = nil
        timeout?.cancel()
        timeout = nil
        let pending = startup
        startup = nil
        pending?.resume(returning: success)
    }

    func render(_ state: LocationRefreshState) {
        let now = Date()
        latest = state
        guard controller != nil, surface.window != nil else { return }
        if layer.status == .failed { layer.flush() }
        guard layer.isReadyForMoreMediaData,
              let sample = Self.frame(state, size: size, now: now, fps: active ? 2 : 20) else { return }
        layer.enqueue(sample)
        if !active { gate.enqueued(at: CACurrentMediaTime()) }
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
        completeStartup(false)
        gate = PiPStartupGate()
        surface.removeFromSuperview()
        layer.flushAndRemoveImage()
        if let (category, mode, options) = previousAudio {
            previousAudio = nil
            let audio = AVAudioSession.sharedInstance()
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(category, mode: mode, options: options)
        }
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ pip: AVPictureInPictureController) {
        Log.info("PiP willStart")
        Task { @MainActor [weak self] in self?.willStart = true }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pip: AVPictureInPictureController) {
        let id = ObjectIdentifier(pip)
        Task { @MainActor [weak self] in
            guard let self, let current = self.controller, ObjectIdentifier(current) == id else { return }
            Log.info("PiP didStart active=\(current.isPictureInPictureActive)")
            self.completeStartup(current.isPictureInPictureActive)
        }
    }

    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        Log.warn("PiP: \(error.localizedDescription)")
        releasePlayer(ObjectIdentifier(pip))
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pip: AVPictureInPictureController) {
        Log.info("PiP didStop")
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
    static func frame(_ state: LocationRefreshState, size: CGSize, now: Date, fps: CMTimeScale = 2) -> CMSampleBuffer? {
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
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: fps), presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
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
        let scale = min(size.width / 360, size.height / 58)
        let width = size.width / scale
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
        icon?.draw(in: CGRect(x: 15 * scale, y: 17 * scale, width: 21 * scale, height: 23 * scale))
        let seconds = remaining(state, now: now)
        if let seconds {
            label(String(format: "0:%02d", seconds), CGRect(x: width - 76, y: 10, width: 65, height: 38),
                  .monospacedDigitSystemFont(ofSize: 22 * scale, weight: .semibold), tint)
        }
        label("iap2loc", CGRect(x: 46, y: 4, width: 130, height: 20),
              .systemFont(ofSize: 14 * scale, weight: .semibold), tint)
        label(state.phase.title(), CGRect(x: 46, y: 22, width: width - (seconds == nil ? 60 : 128), height: 30),
              .systemFont(ofSize: 19 * scale, weight: .semibold), .white)
    }
}
