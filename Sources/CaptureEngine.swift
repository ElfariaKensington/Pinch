import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit
import UniformTypeIdentifiers
import VideoToolbox

@MainActor
final class CaptureEngine {
    private var activeRecorder: StreamRecorder?
    private var clickMonitor: Any?
    private var onStoppedCallback: (() -> Void)?

    var isRecording: Bool {
        activeRecorder != nil
    }

    func captureScreenshot(
        mode: CaptureMode,
        screen: NSScreen,
        region: CGRect?,
        windowID: CGWindowID?,
        format: CaptureFormat,
        outputDirectory: URL,
        destination: SaveDestination,
        showFloatingThumbnail: Bool
    ) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let (filter, fhdSize, sourceRect) = try makeFilterAndGeometry(
                content: content,
                mode: mode,
                screen: screen,
                region: region,
                windowID: windowID,
                scaleToFHD: true
            )

            let config = SCStreamConfiguration()
            config.width = fhdSize.width
            config.height = fhdSize.height
            config.showsCursor = false
            config.captureDynamicRange = (format == .hdr) ? .hdrLocalDisplay : .SDR
            config.pixelFormat = (format == .hdr) ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA
            if let sourceRect {
                config.sourceRect = sourceRect
            }

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            let ext = (format == .hdr) ? "heic" : "png"
            let url = outputDirectory.appendingPathComponent(timestampedFilename(prefix: "Screenshot", ext: ext))

            try writeImage(cgImage, to: url, hdr: format == .hdr)

            let preview = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            handlePostSave(url: url, destination: destination, previewImage: preview, showThumbnail: showFloatingThumbnail, screen: screen)
        } catch {
            showErrorAlert("Screenshot failed", message: error.localizedDescription)
        }
    }

    func startRecording(
        mode: CaptureMode,
        screen: NSScreen,
        region: CGRect?,
        windowID: CGWindowID?,
        format: CaptureFormat,
        includeSystemAudio: Bool,
        microphoneID: String?,
        showMouseClicks: Bool,
        outputDirectory: URL,
        destination: SaveDestination,
        showFloatingThumbnail: Bool,
        onStopped: @escaping () -> Void
    ) async {
        guard activeRecorder == nil else { return }

        do {
            let fullQuality = UserDefaults.standard.bool(forKey: "fullQuality")
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let (filter, fhdSize, sourceRect) = try makeFilterAndGeometry(
                content: content,
                mode: mode,
                screen: screen,
                region: region,
                windowID: windowID,
                scaleToFHD: !fullQuality
            )

            let config: SCStreamConfiguration
            if format == .hdr {
                // Keep the stream and encoder in the same BT.2020 PQ space.
                // Setting only a 10-bit pixel format clips highlights before encoding.
                config = SCStreamConfiguration(preset: .captureHDRRecordingPreservedSDRHDR10)
            } else {
                config = SCStreamConfiguration()
                config.pixelFormat = kCVPixelFormatType_32BGRA
            }
            config.width = fhdSize.width
            config.height = fhdSize.height
            config.minimumFrameInterval = CMTime(value: 1, timescale: fullQuality ? 60 : 30)
            config.queueDepth = fullQuality ? 4 : 8
            config.showsCursor = true
            config.capturesAudio = includeSystemAudio
            config.sampleRate = 48000
            config.channelCount = 2
            if let microphoneID {
                config.captureMicrophone = true
                config.microphoneCaptureDeviceID = microphoneID
            }
            if let sourceRect {
                config.sourceRect = sourceRect
            }

            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            let finalURL = outputDirectory.appendingPathComponent(timestampedFilename(prefix: "Screen Recording", ext: "mp4"))

            let hasAudio = includeSystemAudio || (microphoneID != nil)
            let recorder = try StreamRecorder(
                filter: filter,
                configuration: config,
                finalURL: finalURL,
                width: fhdSize.width,
                height: fhdSize.height,
                isHDR: format == .hdr,
                fullQuality: fullQuality,
                hasAudio: hasAudio,
                screen: screen,
                destination: destination,
                showFloatingThumbnail: showFloatingThumbnail
            )

            self.activeRecorder = recorder
            self.onStoppedCallback = onStopped

            if showMouseClicks {
                installClickRippleMonitor()
            }

            try await recorder.start()
        } catch {
            removeClickRippleMonitor()
            activeRecorder = nil
            onStopped()
            showErrorAlert("Recording failed to start", message: error.localizedDescription)
        }
    }

    func stopRecording() async {
        removeClickRippleMonitor()
        guard let recorder = activeRecorder else { return }
        activeRecorder = nil

        let callback = onStoppedCallback
        onStoppedCallback = nil

        do {
            let result = try await recorder.stop()
            let preview = await generateVideoThumbnail(for: result.finalURL)
            callback?()
            handlePostSave(
                url: result.finalURL,
                destination: result.destination,
                previewImage: preview,
                showThumbnail: result.showFloatingThumbnail,
                screen: result.screen
            )
        } catch {
            callback?()
            showErrorAlert("Failed to finalize recording", message: error.localizedDescription)
        }
    }

    private func makeFilterAndGeometry(
        content: SCShareableContent,
        mode: CaptureMode,
        screen: NSScreen,
        region: CGRect?,
        windowID: CGWindowID?,
        scaleToFHD: Bool
    ) throws -> (SCContentFilter, (width: Int, height: Int), CGRect?) {
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw NSError(domain: "ScreenSnapOverlay", code: 1, userInfo: [NSLocalizedDescriptionKey: "No active display found."])
        }

        let backingScale = screen.backingScaleFactor
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { $0.processID == ownPID }

        if mode.isWindow, let wid = windowID,
           let scWindow = content.windows.first(where: { $0.windowID == wid }) {
            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let rawW = Int(scWindow.frame.width * backingScale)
            let rawH = Int(scWindow.frame.height * backingScale)
            let size = scaleToFHD ? fhdDimensions(width: rawW, height: rawH) : (even(rawW), even(rawH))
            return (filter, size, nil)
        }

        let filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])

        if mode.isRegion, let rect = region {
            // Convert Cocoa bottom-left local screen coordinates to ScreenCaptureKit top-left display coordinates
            let scRect = CGRect(
                x: rect.minX,
                y: screen.frame.height - rect.maxY,
                width: rect.width,
                height: rect.height
            )
            let rawW = Int(rect.width * backingScale)
            let rawH = Int(rect.height * backingScale)
            let size = scaleToFHD ? fhdDimensions(width: rawW, height: rawH) : (even(rawW), even(rawH))
            return (filter, size, scRect)
        }

        let rawW = Int(CGFloat(scDisplay.width) * backingScale)
        let rawH = Int(CGFloat(scDisplay.height) * backingScale)
        let size = scaleToFHD ? fhdDimensions(width: rawW, height: rawH) : (even(rawW), even(rawH))
        return (filter, size, nil)
    }

    private func fhdDimensions(width: Int, height: Int) -> (width: Int, height: Int) {
        let safeW = max(16, width)
        let safeH = max(16, height)
        let targetH = UserDefaults.standard.bool(forKey: "compact1080") ? 1080 : (UserDefaults.standard.bool(forKey: "detail2160") ? 2160 : 1440)
        if safeH <= targetH {
            return (even(safeW), even(safeH))
        }
        let scaledW = Int(round(Double(safeW) * (Double(targetH) / Double(safeH))))
        return (even(scaledW), targetH)
    }

    private func even(_ value: Int) -> Int {
        let v = max(2, value)
        return (v % 2 == 0) ? v : (v - 1)
    }

    private func timestampedFilename(prefix: String, ext: String) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(prefix) \(df.string(from: Date())).\(ext)"
    }

    private func writeImage(_ cgImage: CGImage, to url: URL, hdr: Bool) throws {
        let uti = hdr ? UTType.heic.identifier as CFString : UTType.png.identifier as CFString
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil) else {
            throw NSError(domain: "ScreenSnapOverlay", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not create image destination."])
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        if !CGImageDestinationFinalize(dest) {
            throw NSError(domain: "ScreenSnapOverlay", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to write image file."])
        }
    }

    private func generateVideoThumbnail(for url: URL) async -> NSImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        return await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: .zero) { cgImage, _, _ in
                if let cgImage {
                    continuation.resume(returning: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func handlePostSave(
        url: URL,
        destination: SaveDestination,
        previewImage: NSImage?,
        showThumbnail: Bool,
        screen: NSScreen
    ) {
        switch destination {
        case .mail:
            if let service = NSSharingService(named: .composeEmail) {
                service.perform(withItems: [url])
            } else {
                NSWorkspace.shared.open(url)
            }
        case .quickTimePlayer:
            if let qtURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.QuickTimePlayerX") {
                NSWorkspace.shared.open([url], withApplicationAt: qtURL, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(url)
            }
        case .desktop, .documents, .other:
            if showThumbnail {
                FloatingThumbnailController.show(fileURL: url, previewImage: previewImage, on: screen)
            }
        }
    }

    private func installClickRippleMonitor() {
        removeClickRippleMonitor()
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in
            let pt = NSEvent.mouseLocation
            Task { @MainActor in
                ClickRippleWindow.flash(at: pt)
            }
        }
    }

    private func removeClickRippleMonitor() {
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
    }

    private func showErrorAlert(_ title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }
}

private final class StreamRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct StopResult {
        let finalURL: URL
        let destination: SaveDestination
        let showFloatingThumbnail: Bool
        let screen: NSScreen
    }

    private let stream: SCStream
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let finalURL: URL
    private let screen: NSScreen
    private let destination: SaveDestination
    private let showFloatingThumbnail: Bool

    private let queue = DispatchQueue(label: "local.pinch.capture.writer")
    private var sessionStarted = false
    private var isFinishing = false

    init(
        filter: SCContentFilter,
        configuration: SCStreamConfiguration,
        finalURL: URL,
        width: Int,
        height: Int,
        isHDR: Bool,
        fullQuality: Bool = false,
        hasAudio: Bool,
        screen: NSScreen,
        destination: SaveDestination,
        showFloatingThumbnail: Bool
    ) throws {
        self.finalURL = finalURL
        self.screen = screen
        self.destination = destination
        self.showFloatingThumbnail = showFloatingThumbnail

        if FileManager.default.fileExists(atPath: finalURL.path) {
            try FileManager.default.removeItem(at: finalURL)
        }

        let writer = try AVAssetWriter(outputURL: finalURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let videoSettings: [String: Any]
        if isHDR || fullQuality {
            let usualQuality = UserDefaults.standard.bool(forKey: "compactHDR") ? 0.62 : 0.68
            var compression: [String: Any] = [
                AVVideoQualityKey: fullQuality ? 1.0 : usualQuality,
                AVVideoAllowFrameReorderingKey: true,
                AVVideoMaxKeyFrameIntervalKey: 120,
                AVVideoExpectedSourceFrameRateKey: fullQuality ? 60 : 30,
                AVVideoProfileLevelKey: (isHDR ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String,
            ]
            if isHDR {
                compression[kVTCompressionPropertyKey_HDRMetadataInsertionMode as String] =
                    kVTHDRMetadataInsertionMode_RequestSDRRangePreservation
            }
            videoSettings = [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: compression,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: isHDR ? AVVideoColorPrimaries_ITU_R_2020 : AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: isHDR ? AVVideoTransferFunction_SMPTE_ST_2084_PQ : AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: isHDR ? AVVideoYCbCrMatrix_ITU_R_2020 : AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
            ]
        } else {
            videoSettings = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 7_500_000,
                    AVVideoAllowFrameReorderingKey: true,
                    AVVideoMaxKeyFrameIntervalKey: 120,
                    AVVideoExpectedSourceFrameRateKey: 30,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                ],
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
            ]
        }

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(vInput) else {
            throw NSError(domain: "ScreenSnapOverlay", code: 4, userInfo: [NSLocalizedDescriptionKey: "Cannot add video writer input."])
        }
        writer.add(vInput)

        var aInput: AVAssetWriterInput?
        if hasAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                aInput = input
            }
        }

        self.writer = writer
        self.videoInput = vInput
        self.audioInput = aInput
        self.stream = SCStream(filter: filter, configuration: configuration, delegate: nil)

        super.init()

        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if configuration.capturesAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        }
        if configuration.captureMicrophone {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
        }
    }

    func start() async throws {
        writer.startWriting()
        try await stream.startCapture()
    }

    func stop() async throws -> StopResult {
        try await stream.stopCapture()
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                isFinishing = true
                videoInput.markAsFinished()
                audioInput?.markAsFinished()
                writer.finishWriting {
                    continuation.resume()
                }
            }
        }
        if let err = writer.error {
            throw err
        }
        return StopResult(
            finalURL: finalURL,
            destination: destination,
            showFloatingThumbnail: showFloatingThumbnail,
            screen: screen
        )
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isFinishing, sampleBuffer.isValid else { return }

        if type == .screen {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: statusRaw),
                  status == .complete else {
                return
            }

            if !sessionStarted {
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                writer.startSession(atSourceTime: pts)
                sessionStarted = true
            }

            if videoInput.isReadyForMoreMediaData {
                videoInput.append(sampleBuffer)
            }
        } else if type == .audio || type == .microphone {
            guard sessionStarted, let audioInput, audioInput.isReadyForMoreMediaData else { return }
            audioInput.append(sampleBuffer)
        }
    }
}

@MainActor
private enum ClickRippleWindow {
    static func flash(at screenPoint: NSPoint) {
        let size: CGFloat = 44
        let frame = NSRect(x: screenPoint.x - size / 2, y: screenPoint.y - size / 2, width: size, height: size)
        let win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.backgroundColor = .clear
        win.isOpaque = false
        win.ignoresMouseEvents = true
        win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)

        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: NSRect(x: 4, y: 4, width: size - 8, height: size - 8), transform: nil)
        ring.fillColor = NSColor.clear.cgColor
        ring.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        ring.lineWidth = 3.0
        view.layer?.addSublayer(ring)

        win.contentView = view
        win.orderFront(nil)

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.3
            win.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                win.orderOut(nil)
            }
        })
    }
}
