import AppKit
import XCTest
@testable import Proof

final class CaptureShortcutTests: XCTestCase {
    func testOlderPreferencesDefaultToLocalWithoutAddingGlobalKeyBindings() throws {
        let data = Data(#"{"shortcuts":{"captureArea":{"keyCode":20,"modifiers":768}}}"#.utf8)
        let prefs = try JSONDecoder().decode(Preferences.self, from: data)

        XCTAssertEqual(prefs.captureSaveDestination, .local)
        XCTAssertEqual(prefs.shortcut(for: .captureArea)?.displayString, "⇧⌘3")
        XCTAssertNil(prefs.shortcut(for: .captureAndAnnotate))
        XCTAssertNil(prefs.shortcut(for: .captureAndSave))
    }

    func testCloudDestinationIsStoredIndependentlyOfShareButtons() throws {
        var prefs = Preferences()
        prefs.captureSaveDestination = .wordpress
        prefs.publicDestination = .none

        let restored = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))

        XCTAssertEqual(restored.captureSaveDestination.provider, .wordpress)
        XCTAssertNil(restored.destination(for: .public))
    }

    @MainActor
    func testCaptureAndSaveWritesToCapturesFolderInEditorMode() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var prefs = Preferences()
        prefs.saveFolderPath = folder.path
        prefs.playSound = false
        prefs.afterCapture = .editor
        prefs.saveAfterCapture = false
        prefs.showQuickAccess = false
        let state = AppState(prefs: prefs)

        state.finish(try capture(), output: .save(.local))

        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.map(\.pathExtension), ["png"])
        XCTAssertNil(state.lastEditorModel)
        XCTAssertEqual(state.prefs.afterCapture, .editor)
    }

    @MainActor
    func testCloudDestinationUploadsAndCopiesEvenWithEditorButtonsOff() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = ShareHistory(fileURL: folder.appendingPathComponent("shares.json"))
        var requestedProviders: [ProviderKind] = []
        var copiedLink: URL?
        let sharing = SharingController(history: history, makeProvider: { kind in
            requestedProviders.append(kind)
            return CaptureUploadStub(kind: kind)
        }, draftsFolder: folder, writeLink: { url in
            copiedLink = url
            return true
        })
        sharing.prefs = {
            var prefs = Preferences()
            prefs.privateDestination = .none
            prefs.publicDestination = .none
            prefs.copyLinkAfterShare = false
            return prefs
        }
        let completed = expectation(description: "Upload success")
        let sink = CaptureUploadSink(completed: completed)
        let capture = try capture()
        sharing.shareAndCopyLink(capture.image, pointSize: capture.pointSize, title: "Test", provider: .wordpress, from: sink)
        await fulfillment(of: [completed], timeout: 3)

        XCTAssertEqual(requestedProviders, [.wordpress])
        XCTAssertEqual(copiedLink, CaptureUploadStub.link)
        XCTAssertEqual(history.records.first?.result.url, CaptureUploadStub.link)
        XCTAssertEqual(sink.confirmation?.copied, true)
    }

    private func capture() throws -> Capture {
        let image = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        return Capture(image: image, pointSize: CGSize(width: 8, height: 8), kind: .area, appName: nil, date: Date())
    }
}

private struct CaptureUploadStub: ShareProvider {
    static let link = URL(string: "https://example.com/capture.png")!
    let kind: ProviderKind
    let isReady = true
    let destinationLabel: String? = nil
    let maxBytes: Int? = nil

    func upload(_ file: ShareFile, progress: @escaping @Sendable (Double) -> Void) async throws -> ShareResult {
        XCTAssertGreaterThan(file.byteCount, 0)
        return ShareResult(url: Self.link, directURL: nil, receipt: ShareReceipt(kind: kind, identifiers: [:]))
    }

    func delete(_ receipt: ShareReceipt) async throws -> ShareDeletionResult { .deleted }
}

private final class CaptureUploadSink: ShareSink {
    var uploadProgress: Double?
    var uploadLabel = ""
    var confirmation: ShareConfirmation?
    let completed: XCTestExpectation

    init(completed: XCTestExpectation) { self.completed = completed }

    func flash(_ message: String) {}

    func showError(_ message: String) {
        XCTFail(message)
        completed.fulfill()
    }

    func shareSucceeded(_ confirmation: ShareConfirmation) {
        self.confirmation = confirmation
        completed.fulfill()
    }
}
