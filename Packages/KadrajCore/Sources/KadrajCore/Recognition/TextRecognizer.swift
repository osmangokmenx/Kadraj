import CoreGraphics
import Foundation
import Vision

public struct RecognizedLine: Sendable, Equatable {
    public var text: String
    /// Top-left pixel coordinates.
    public var box: CGRect
    public init(text: String, box: CGRect) {
        self.text = text
        self.box = box
    }
}

public struct RecognizedCode: Sendable, Equatable {
    public var payload: String
    public var isQR: Bool
}

public struct RecognitionResult: Sendable, Equatable {
    public var lines: [RecognizedLine] = []
    public var codes: [RecognizedCode] = []
    public init(lines: [RecognizedLine] = [], codes: [RecognizedCode] = []) {
        self.lines = lines
        self.codes = codes
    }

    public func text(keepLineBreaks: Bool) -> String { TextAssembler.join(lines, keepLineBreaks: keepLineBreaks) }
}

public enum TextRecognizer {
    /// Languages offered in settings that the installed Vision revision supports.
    public static func supportedLanguages() -> [String] {
        (try? VNRecognizeTextRequest().supportedRecognitionLanguages()) ?? ["en-US"]
    }

    /// An empty `languages` list turns on automatic detection, with Turkish and English as the first guesses.
    public static func recognize(_ image: SendableImage, languages: [String] = [], codes: Bool = true, fast: Bool = false) async throws -> RecognitionResult {
        try await Task.detached(priority: fast ? .utility : .userInitiated) {
            let supported = Set(supportedLanguages())
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.usesLanguageCorrection = true
            text.automaticallyDetectsLanguage = languages.isEmpty
            let preferred = languages.isEmpty ? ["tr-TR", "en-US"] : languages
            text.recognitionLanguages = preferred.filter(supported.contains)
            let barcodes = VNDetectBarcodesRequest()
            let handler = VNImageRequestHandler(cgImage: image.cgImage)
            try handler.perform(codes ? [text, barcodes] : [text])
            try Task.checkCancellation()
            let width = CGFloat(image.width), height = CGFloat(image.height)
            let lines = (text.results ?? []).compactMap { observation -> RecognizedLine? in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                let b = observation.boundingBox
                return RecognizedLine(text: candidate.string, box: CGRect(x: b.minX * width, y: (1 - b.maxY) * height, width: b.width * width, height: b.height * height))
            }
            var seen = Set<String>()
            let found = codes ? (barcodes.results ?? []).compactMap { result -> RecognizedCode? in
                guard let payload = result.payloadStringValue, seen.insert(payload).inserted else { return nil }
                return RecognizedCode(payload: payload, isQR: result.symbology == .qr || result.symbology == .microQR)
            } : []
            return RecognitionResult(lines: lines, codes: found)
        }.value
    }

    /// Boxes of text lines, for the snapping highlighter.
    public static func lineBoxes(_ image: SendableImage) async -> [CGRect] {
        (try? await recognize(image, codes: false).lines.map(\.box)) ?? []
    }
}

public enum TextAssembler {
    /// Joins lines in reading order. Without line breaks, paragraphs stay separate and split words are healed.
    public static func join(_ lines: [RecognizedLine], keepLineBreaks: Bool) -> String {
        let sorted = rows(lines)
        guard !keepLineBreaks else {
            return sorted.map { $0.map(\.text).joined(separator: " ") }.joined(separator: "\n")
        }
        var output = ""
        var lastBox: CGRect?
        for row in sorted {
            let text = row.map(\.text).joined(separator: " ")
            let box = row.reduce(CGRect.null) { $0.union($1.box) }
            if let lastBox {
                let gap = box.minY - lastBox.maxY
                if gap > min(box.height, lastBox.height) * 0.9 {
                    output += "\n\n"
                } else if output.hasSuffix("-"), text.first?.isLowercase == true {
                    output.removeLast()
                } else {
                    output += " "
                }
            }
            output += text
            lastBox = box
        }
        return output
    }

    private static func rows(_ lines: [RecognizedLine]) -> [[RecognizedLine]] {
        var rows: [[RecognizedLine]] = []
        for line in lines.sorted(by: { $0.box.midY < $1.box.midY }) {
            if let last = rows.last?.first, abs(last.box.midY - line.box.midY) < min(last.box.height, line.box.height) * 0.5 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.map { $0.sorted { $0.box.minX < $1.box.minX } }
    }
}
