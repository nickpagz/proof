import CoreGraphics
import CoreText
import Foundation
import XCTest
@testable import Proof

final class TextRecognitionTests: XCTestCase {
    func testRecognizesScreenTextAndReturnsEmptyForBlankImage() async throws {
        let text = try await TextRecognition.recognize(try makeImage("Proof Capture Text"), preferredLanguage: nil)
        XCTAssertEqual(text, "Proof Capture Text")

        let blank = try await TextRecognition.recognize(try makeImage(""), preferredLanguage: nil)
        XCTAssertTrue(blank.isEmpty)
    }

    func testLanguagePreferenceRoundTripsAndDefaultsToAutomaticForExistingUsers() throws {
        let previous = try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8))
        XCTAssertNil(previous.textRecognitionLanguage)

        var prefs = previous
        prefs.textRecognitionLanguage = "de"
        let restored = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
        XCTAssertEqual(restored.textRecognitionLanguage, "de")
    }

    func testRecognizesGermanWithAnExplicitLanguage() async throws {
        let phrase = "Grüße aus München"
        let text = try await TextRecognition.recognize(try makeImage(phrase), preferredLanguage: "de")
        XCTAssertEqual(text, phrase)
    }

    private func makeImage(_ text: String) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 720, height: 140, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 720, height: 140))
        let attributedText = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 48, nil),
        ])
        context.textPosition = CGPoint(x: 24, y: 52)
        CTLineDraw(CTLineCreateWithAttributedString(attributedText), context)
        return try XCTUnwrap(context.makeImage())
    }
}
