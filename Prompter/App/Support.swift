import AVFoundation
import CoreText
import Photos
import SwiftUI
import UIKit

enum Fonts {
    static let prompterName = "OpenSans-Regular"

    /// Registers every .ttf/.otf in the bundle for this process, so Info.plist needs no UIAppFonts.
    static func registerBundledFonts() {
        let bundle = Bundle.main
        var urls: [URL] = []
        for ext in ["ttf", "otf"] {
            urls += bundle.urls(forResourcesWithExtension: ext, subdirectory: nil) ?? []
            urls += bundle.urls(forResourcesWithExtension: ext, subdirectory: "Fonts") ?? []
        }
        for url in urls {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// Open Sans when bundled, the system font otherwise.
    static func prompter(size: CGFloat) -> UIFont {
        UIFont(name: prompterName, size: size) ?? .systemFont(ofSize: size, weight: .regular)
    }

    static var hasOpenSans: Bool { UIFont(name: prompterName, size: 12) != nil }

    /// Average advance of one character (spaces included) in running English text.
    static func averageCharacterWidth(_ font: UIFont) -> CGFloat {
        let sample = "The quick brown fox jumps over the lazy dog while we read the script aloud. " as NSString
        return sample.size(withAttributes: [.font: font]).width / CGFloat(sample.length)
    }
}

enum Device {
    /// iPad gets glass mode, the Mac remote and bigger text; the iPhone app stays as it was.
    static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
}

enum Theme {
    static let background = Color(red: 0.165, green: 0.169, blue: 0.184)
    static let band = Color(red: 0.106, green: 0.110, blue: 0.122)
    static let panel = Color(red: 0.122, green: 0.125, blue: 0.141)
    static let inner = Color(red: 0.090, green: 0.094, blue: 0.106)
    static let control = Color(red: 0.180, green: 0.184, blue: 0.200)
    static let stroke = Color.white.opacity(0.09)
    static let accent = Color(red: 0.490, green: 0.459, blue: 0.949)
    static let record = Color(red: 0.949, green: 0.290, blue: 0.290)
    static let live = Color(red: 0.235, green: 0.800, blue: 0.408)
}

enum Haptics {
    static func tick() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func thump() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

enum Permissions {
    static func camera() async -> Bool { await request(.video) }
    static func microphone() async -> Bool { await request(.audio) }

    private static func request(_ type: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: type)
        default: return false
        }
    }

    static func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

enum PhotoSaver {
    struct Denied: LocalizedError {
        var errorDescription: String? { "Prompter can't add videos to Photos. Allow it in Settings › Prompter › Photos." }
    }

    static func save(videoAt url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw Denied() }
        // Move, not copy: a ProRes take can be many gigabytes.
        let options = PHAssetResourceCreationOptions()
        options.shouldMoveFile = true
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: options)
        }
    }
}

enum ScriptImport {
    /// Reads a picked .txt, .md or .rtf file as plain text.
    static func read(_ url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        if ext == "rtf" || ext == "rtfd" {
            let attributed = try NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
            return attributed.string
        }
        var encoding = String.Encoding.utf8
        let text: String
        if let detected = try? String(contentsOf: url, usedEncoding: &encoding) {
            text = detected
        } else {
            text = try String(contentsOf: url, encoding: .utf8)
        }
        return ext == "md" || ext == "markdown" ? MarkdownStrip.strip(text) : text
    }
}

enum Storage {
    static func freeBytes() -> Int64? {
        let values = try? FileManager.default.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct AppAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var offersSettings = false

    static let cameraDenied = AppAlert(title: "Camera access is off", message: "Allow the camera in Settings to record over your script.", offersSettings: true)
    static let micDenied = AppAlert(title: "Microphone access is off", message: "Allow the microphone in Settings to record sound and follow your voice.", offersSettings: true)
    static let speechDenied = AppAlert(title: "Speech recognition is off", message: "Allow speech recognition in Settings, or switch to fixed speed.", offersSettings: true)
}

/// Keeps the app alive long enough to finish writing a take after it leaves the screen.
final class BackgroundTask {
    private var id = UIBackgroundTaskIdentifier.invalid

    static func begin(_ name: String) -> BackgroundTask {
        let task = BackgroundTask()
        task.id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak task] in task?.end() }
        return task
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

struct Take: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}
