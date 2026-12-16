import CoreGraphics
import Foundation
import Vision

enum TextRecognition {
    static var supportedLanguages: [String] {
        RecognizeTextRequest().supportedRecognitionLanguages.map(\.minimalIdentifier)
    }

    static func recognize(_ image: CGImage, preferredLanguage: String?) async throws -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Language correction can stall the first request and can rewrite literal UI strings.
        request.usesLanguageCorrection = false
        if let preferredLanguage,
           let language = request.supportedRecognitionLanguages.first(where: { $0.minimalIdentifier == preferredLanguage }) {
            request.recognitionLanguages = [language]
        } else {
            request.automaticallyDetectsLanguage = true
        }
        let observations = try await request.perform(on: image)
        return observations.compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
