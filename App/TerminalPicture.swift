import AVKit
import SwiftUI

/// Explicitly requested, read-only view of one session. Never follows tab selection.
@MainActor
final class TerminalPicture: NSObject, ObservableObject, AVPictureInPictureControllerDelegate,
                             AVPictureInPictureSampleBufferPlaybackDelegate {
    static let shared = TerminalPicture()
    @Published private(set) var hostID: UUID?
    private weak var session: Session?
    private weak var workspace: Workspace?
    private var controller: AVPictureInPictureController?
    private var anchor: UIView?
    private var frames: Task<Void, Never>?
    private var audioActive = false

    func toggle(_ target: Session, workspace: Workspace) {
        if target === session { finish(); return }
        finish()
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let window = target.terminal.window, target.state == .online else {
            workspace.problem = "此设备或当前会话无法使用画中画。"
            return
        }
        self.workspace = workspace
        session = target
        hostID = target.id
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try audio.setActive(true)
            audioActive = true
        } catch { finish("无法启用画中画。"); return }
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 9))
        let layer = AVSampleBufferDisplayLayer()
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        window.insertSubview(view, at: 0)
        anchor = view
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let pip = AVPictureInPictureController(contentSource: source)
        pip.requiresLinearPlayback = true
        pip.delegate = self
        controller = pip
        frames = Task { @MainActor [weak self] in
            guard let self else { return }
            self.draw(on: layer)
            for _ in 0..<35 where !pip.isPictureInPicturePossible {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard self.controller === pip, !Task.isCancelled else { return }
            guard pip.isPictureInPicturePossible else { self.finish("当前无法开启画中画，请稍后重试。"); return }
            pip.startPictureInPicture()
            while !Task.isCancelled && self.controller === pip {
                self.draw(on: layer)
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    func stop(ifShowing target: Session) { if session === target { finish() } }

    private func finish(_ error: String? = nil) {
        frames?.cancel()
        frames = nil
        controller?.delegate = nil
        controller?.stopPictureInPicture()
        controller = nil
        anchor?.removeFromSuperview()
        anchor = nil
        if audioActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            audioActive = false
        }
        if let error { workspace?.problem = error }
        session = nil
        workspace = nil
        hostID = nil
    }

    private func draw(on layer: AVSampleBufferDisplayLayer) {
        guard let session else { finish(); return }
        if layer.status == .failed { layer.flush() }
        guard layer.isReadyForMoreMediaData else { return }
        var rows = session.terminal.terminalStateSnapshot().visibleRows.map(\.text)
        while rows.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { rows.removeLast() }
        var pixel: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                          kCVPixelBufferCGBitmapContextCompatibilityKey as String: true] as [String: Any]
        guard CVPixelBufferCreate(nil, 960, 540, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixel) == kCVReturnSuccess,
              let pixel else { return }
        CVPixelBufferLockBaseAddress(pixel, [])
        autoreleasepool {
            let flags = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: 960, height: 540,
                                          bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags) else { return }
            context.setFillColor(UIColor(white: 0.065, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 960, height: 540))
            context.translateBy(x: 0, y: 540)
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            let lines = [session.host.name] + Array(rows.suffix(15))
            let longest = lines.map(\.count).max() ?? 64
            let fontSize = min(24, max(14, 1500 / CGFloat(max(1, longest))))
            for (idx, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 20, y: 12 + idx * 32), withAttributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: fontSize, weight: .medium),
                    .foregroundColor: idx == 0 ? UIColor.systemOrange : UIColor.white
                ])
            }
        }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixel,
                                                           formatDescriptionOut: &format) == noErr, let format else { return }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 1),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        if CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixel,
            formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample {
            layer.enqueue(sample)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pip: AVPictureInPictureController) {
        Task { @MainActor in if controller === pip { finish() } }
    }
    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in if controller === pip { finish(error.localizedDescription) } }
    }
    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController,
                                   restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in
            if let workspace, let hostID, controller === pip {
                workspace.dismissChat()
                workspace.selection = hostID
                workspace.tab = .terminal
                completionHandler(true)
            } else { completionHandler(false) }
        }
    }
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pip: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pip: AVPictureInPictureController) -> Bool { false }
    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController, setPlaying playing: Bool) {}
    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ pip: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) { completionHandler() }
}
