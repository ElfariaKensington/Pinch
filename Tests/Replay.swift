
// Test-only extension compiled in the same file as the original private writer.
// Supply decoded HDR frames with their original timestamps, without opening a live stream.
extension StreamRecorder {
    @MainActor static func replay(_ source: URL, _ output: URL) async throws {
        let asset = AVURLAsset(url: source)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let size = try await track.load(.naturalSize)
        let reader = try AVAssetReader(asset: asset)
        let frames = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        ])
        reader.add(frames)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(size.width)
        configuration.height = Int(size.height)
        let recorder = try StreamRecorder(filter: SCContentFilter(), configuration: configuration,
            finalURL: output, width: Int(size.width), height: Int(size.height), isHDR: true,
            hasAudio: false, screen: NSScreen.main!, destination: .other, showFloatingThumbnail: false)
        guard reader.startReading(), recorder.writer.startWriting() else { fatalError("Start failed") }
        var count = 0
        while let sample = frames.copyNextSampleBuffer() {
            let array = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true)!
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(array, 0), to: NSMutableDictionary.self)
            dict[SCStreamFrameInfo.status.rawValue] = SCFrameStatus.complete.rawValue
            while !recorder.videoInput.isReadyForMoreMediaData {
                if let error = recorder.writer.error { throw error }
                try await Task.sleep(for: .milliseconds(1))
            }
            recorder.stream(recorder.stream, didOutputSampleBuffer: sample, of: .screen)
            count += 1
        }
        if let error = reader.error { throw error }
        precondition(recorder.sessionStarted)
        recorder.videoInput.markAsFinished()
        await recorder.writer.finishWriting()
        if let error = recorder.writer.error { throw error }
        print("Replayed", count, "frames")
    }
}

@main struct Replay {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let args = CommandLine.arguments
        try await StreamRecorder.replay(URL(fileURLWithPath: args[1]), URL(fileURLWithPath: args[2]))
    }
}
