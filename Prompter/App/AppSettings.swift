import Foundation
import Observation
import Speech
import UIKit

enum ScrollMode: String, CaseIterable, Identifiable {
    case speech, fixed
    var id: String { rawValue }
    var title: String { self == .speech ? "Speech recognition" : "Fixed speed" }
    var symbol: String { self == .speech ? "waveform" : "gauge.with.dots.needle.33percent" }
}

enum VideoQuality: String, CaseIterable, Identifiable {
    /// ProRes 422 HQ, like the Camera app's ProRes. About 5 GB a minute at 4K.
    case proRes
    /// HEVC, a small fraction of the size.
    case hevc
    var id: String { rawValue }
    var title: String { self == .proRes ? "ProRes 4K" : "HEVC 4K" }
    var detail: String { self == .proRes ? "Max quality · about 5 GB a minute" : "Smaller files · about 0.3 GB a minute" }
}

enum TextAlign: String, CaseIterable, Identifiable {
    case left, center, right
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .left: return "text.alignleft"
        case .center: return "text.aligncenter"
        case .right: return "text.alignright"
        }
    }
    var nsAlignment: NSTextAlignment {
        switch self {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        }
    }
}

/// Everything the user sets, persisted in UserDefaults.
@Observable
final class AppSettings {
    /// iPad text is read from further away, through glass.
    static var fontSizeRange: ClosedRange<Double> { Device.isPad ? 16...120 : 16...50 }
    static var defaultFontSize: Double { Device.isPad ? 60 : 27 }

    var fontSize: Double { didSet { store.set(fontSize, forKey: Key.fontSize) } }
    var alignment: TextAlign { didSet { store.set(alignment.rawValue, forKey: Key.alignment) } }
    var scrollMode: ScrollMode { didSet { store.set(scrollMode.rawValue, forKey: Key.scrollMode) } }
    var speedPercent: Int { didSet { store.set(speedPercent, forKey: Key.speed) } }
    var localeID: String { didSet { store.set(localeID, forKey: Key.locale) } }
    var mirrorVideo: Bool { didSet { store.set(mirrorVideo, forKey: Key.mirror) } }
    var videoQuality: VideoQuality { didSet { store.set(videoQuality.rawValue, forKey: Key.quality) } }
    var script: String { didSet { store.set(script, forKey: Key.script) } }
    /// When the script last changed, in ms since 1970: the newer of the iPad's and the Mac's
    /// copies wins when the remote reconnects. 0 for a script from before the remote.
    var scriptChangedAt: Double { didSet { store.set(scriptChangedAt, forKey: Key.scriptChangedAt) } }
    /// iPad under a beam-splitter: black screen, script only, flipped for the reflection.
    var glassMode: Bool { didSet { store.set(glassMode, forKey: Key.glass) } }
    var flipHorizontal: Bool { didSet { store.set(flipHorizontal, forKey: Key.flipHorizontal) } }
    var flipVertical: Bool { didSet { store.set(flipVertical, forKey: Key.flipVertical) } }
    /// Glass mode's text box, set from the Mac canvas. Nil is the standard full-screen layout.
    var glassBox: TextBox? { didSet { store.set(glassBox?.json, forKey: Key.glassBox) } }

    @ObservationIgnored private let store: UserDefaults

    private enum Key {
        static let fontSize = "text.fontSize"
        static let alignment = "text.alignment"
        static let scrollMode = "scroll.mode"
        static let speed = "scroll.speedPercent"
        static let locale = "speech.locale"
        static let mirror = "camera.mirror"
        static let quality = "video.quality"
        static let script = "script.text"
        static let scriptChangedAt = "script.changedAt"
        static let glass = "glass.enabled"
        static let flipHorizontal = "glass.flipHorizontal"
        static let flipVertical = "glass.flipVertical"
        static let glassBox = "glass.box"
    }

    init(store: UserDefaults = .standard) {
        self.store = store
        let size = store.object(forKey: Key.fontSize) as? Double ?? Self.defaultFontSize
        fontSize = min(Self.fontSizeRange.upperBound, max(Self.fontSizeRange.lowerBound, size))
        alignment = TextAlign(rawValue: store.string(forKey: Key.alignment) ?? "") ?? .center
        scrollMode = ScrollMode(rawValue: store.string(forKey: Key.scrollMode) ?? "") ?? .speech
        speedPercent = ScrollSpeed.clamp(store.object(forKey: Key.speed) as? Int ?? ScrollSpeed.defaultPercent)
        localeID = store.string(forKey: Key.locale) ?? "en-US"
        mirrorVideo = store.object(forKey: Key.mirror) as? Bool ?? true
        videoQuality = VideoQuality(rawValue: store.string(forKey: Key.quality) ?? "") ?? .proRes
        script = store.string(forKey: Key.script) ?? SampleScript.text
        scriptChangedAt = store.double(forKey: Key.scriptChangedAt)
        // bool(forKey:) also reads "YES"/"NO" launch arguments (-glass.enabled NO) in the Simulator.
        glassMode = store.object(forKey: Key.glass) == nil ? Device.isPad : store.bool(forKey: Key.glass)
        flipHorizontal = store.object(forKey: Key.flipHorizontal) == nil ? true : store.bool(forKey: Key.flipHorizontal)
        flipVertical = store.bool(forKey: Key.flipVertical)
        glassBox = TextBox(json: store.dictionary(forKey: Key.glassBox))
    }
}

struct SpeechLanguage: Identifiable, Equatable {
    let id: String
    let name: String
    let shortName: String
    let flag: String
}

enum SpeechLanguages {
    private static let candidates = ["en-US", "en-GB", "en-AU", "en-CA", "en-IN", "es-ES", "es-MX", "fr-FR", "de-DE", "it-IT", "pt-BR"]

    static let available: [SpeechLanguage] = {
        let supported = Set(SFSpeechRecognizer.supportedLocales().map { $0.identifier.replacingOccurrences(of: "_", with: "-") })
        let ids = supported.isEmpty ? candidates : candidates.filter { supported.contains($0) }
        return ids.map(language(for:))
    }()

    static func language(for id: String) -> SpeechLanguage {
        let locale = Locale(identifier: id)
        let languageCode = locale.language.languageCode?.identifier ?? id
        let region = locale.region?.identifier ?? ""
        let language = Locale.current.localizedString(forLanguageCode: languageCode) ?? id
        let regionName = Locale.current.localizedString(forRegionCode: region) ?? region
        return SpeechLanguage(
            id: id,
            name: region.isEmpty ? language : "\(language) (\(regionName))",
            shortName: language,
            flag: flag(for: region)
        )
    }

    private static func flag(for region: String) -> String {
        guard region.count == 2 else { return "" }
        return region.uppercased().unicodeScalars
            .compactMap { UnicodeScalar(127_397 + $0.value) }
            .map(String.init)
            .joined()
    }
}
