import AppKit
import AVFoundation

enum CaptureMode: String, CaseIterable, Codable, Sendable {
    case captureScreen
    case captureWindow
    case captureRegion
    case recordScreen
    case recordWindow
    case recordRegion

    var isRecording: Bool {
        switch self {
        case .recordScreen, .recordWindow, .recordRegion:
            return true
        case .captureScreen, .captureWindow, .captureRegion:
            return false
        }
    }

    var isRegion: Bool {
        self == .captureRegion || self == .recordRegion
    }

    var isWindow: Bool {
        self == .captureWindow || self == .recordWindow
    }

    var tooltip: String {
        switch self {
        case .captureScreen: return "Capture Entire Screen"
        case .captureWindow: return "Capture Selected Window"
        case .captureRegion: return "Capture Selected Portion"
        case .recordScreen: return "Record Entire Screen"
        case .recordWindow: return "Record Selected Window"
        case .recordRegion: return "Record Selected Portion"
        }
    }
}

enum SaveDestination: String, CaseIterable, Codable, Sendable {
    case desktop
    case documents
    case mail
    case quickTimePlayer
    case other

    var title: String {
        switch self {
        case .desktop: return "Desktop"
        case .documents: return "Documents"
        case .mail: return "Mail"
        case .quickTimePlayer: return "QuickTime Player"
        case .other: return "Other Location..."
        }
    }
}

enum TimerOption: Int, CaseIterable, Codable, Sendable {
    case none = 0
    case fiveSeconds = 5
    case tenSeconds = 10

    var title: String {
        switch self {
        case .none: return "None"
        case .fiveSeconds: return "5 Seconds"
        case .tenSeconds: return "10 Seconds"
        }
    }
}

enum CaptureFormat: String, CaseIterable, Codable, Sendable {
    case sdr
    case hdr

    var title: String {
        switch self {
        case .sdr: return "SDR"
        case .hdr: return "HDR"
        }
    }
}
