// Feeds a synthesised recording of a script through on-device speech recognition and the
// Aligner, printing cursor progress. Pass if the final cursor is within 5 tokens of the end
// and the cursor never regresses more than 3 tokens. Adapted from Notch Reader's nr-align-check.
//
// Usage: prompter-align-check --script FILE --audio FILE [--locale en-US] [--result FILE] [--trace]
// Run through Scripts/qa-synthetic-audio.sh, which wraps this in an .app so the Speech
// Recognition permission prompt is attributed to it (not to the launching shell).
import Foundation
import Speech
import PrompterCore

var scriptPath = ""
var audioPath = ""
var localeID = "en-US"
var resultPath: String? = nil
var it = CommandLine.arguments.dropFirst().makeIterator()
while let a = it.next() {
    switch a {
    case "--script": scriptPath = it.next() ?? ""
    case "--audio": audioPath = it.next() ?? ""
    case "--locale": localeID = it.next() ?? localeID
    case "--result": resultPath = it.next()
    default: break
    }
}

func finish(_ pass: Bool, _ summary: String) -> Never {
    let line = "RESULT: \(pass ? "PASS" : "FAIL") — \(summary)"
    print(line)
    if let p = resultPath { try? line.write(toFile: p, atomically: true, encoding: .utf8) }
    exit(pass ? 0 : 1)
}

guard let text = try? String(contentsOfFile: scriptPath, encoding: .utf8) else { finish(false, "cannot read script \(scriptPath)") }
guard FileManager.default.fileExists(atPath: audioPath) else { finish(false, "cannot read audio \(audioPath)") }

let tokens = Tokenizer.tokenize(text)
let aligner = Aligner(scriptTokens: tokens.map(\.text))
let total = tokens.count
print("script: \(total) tokens; audio: \(audioPath); locale: \(localeID)")

var maxRegression = 0
var updates = 0
var lastCursor = 0
var finished = false
var partials = 0
var clock: TimeInterval = 0
let trace = CommandLine.arguments.contains("--trace")

SFSpeechRecognizer.requestAuthorization { status in
    DispatchQueue.main.async {
        guard status == .authorized else { finish(false, "speech recognition not authorized (\(status.rawValue)) — allow it in System Settings › Privacy › Speech Recognition") }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)), recognizer.isAvailable else {
            finish(false, "recognizer unavailable for \(localeID)")
        }
        let request = SFSpeechURLRecognitionRequest(url: URL(fileURLWithPath: audioPath))
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.taskHint = .dictation
        request.contextualStrings = ScriptVocabulary.contextualStrings(tokens)
        print("on-device: \(request.requiresOnDeviceRecognition)")
        recognizer.recognitionTask(with: request) { result, error in
            if let result {
                let segs = result.bestTranscription.segments
                let words = segs.map(\.substring)
                // File requests can report zero timestamps, so keep a monotonic virtual clock:
                // audio time when known, else 200 ms per partial (about the live cadence).
                let audioT = (segs.last?.timestamp ?? 0) + (segs.last?.duration ?? 0)
                clock = max(audioT, clock + 0.2)
                let t = clock
                partials += 1
                if trace { print(String(format: "  partial %3d: %3d words, audio t=%.2f, final=%d, …%@", partials, words.count, audioT, result.isFinal ? 1 : 0, words.suffix(4).joined(separator: " "))) }
                if let c = aligner.update(words: words, at: t) {
                    updates += 1
                    if c < lastCursor { maxRegression = max(maxRegression, lastCursor - c) }
                    lastCursor = c
                    print(String(format: "[%6.2fs] cursor %3d/%d  score %.2f  …%@", t, c, total, aligner.lastScore, words.suffix(6).joined(separator: " ")))
                }
                if result.isFinal && !finished {
                    finished = true
                    let ok = aligner.cursor >= total - 5 && maxRegression <= 3
                    finish(ok, "final cursor \(aligner.cursor)/\(total), max regression \(maxRegression) tokens, \(updates) cursor updates over \(partials) partial results, transcript \(words.count) words")
                }
            }
            if let error, !finished {
                finished = true
                let ok = aligner.cursor >= total - 5 && maxRegression <= 3
                finish(ok, "ended with error (\((error as NSError).code)): final cursor \(aligner.cursor)/\(total), max regression \(maxRegression)")
            }
        }
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 240) { finish(false, "timeout; cursor \(aligner.cursor)/\(total)") }
RunLoop.main.run()
