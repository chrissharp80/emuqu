@testable import Emuqu
import os
import XCTest

/// The Whisper model is loaded only from files pinned to one commit and
/// checked against hashes built into the app (`WhisperModelManifest`).
final class WhisperModelStoreTests: XCTestCase {
    private func temporaryRoot() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WhisperModelStore-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: root)
            } catch {
                // swallow-ok: the folder is temporary and may never have been created.
            }
        }
        return root
    }

    /// A transport that answers every request with `body`, counting requests.
    private func transport(_ body: Data, counter: RequestCounterBox) -> HTTPTransport {
        HTTPTransport { request in
            counter.increment()
            let url = request.url ?? URL(fileURLWithPath: "/")
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? URLResponse()
            return (body, response)
        }
    }

    func testAFileWithTheWrongHashIsNotKept() async {
        let root = temporaryRoot()
        let file = WhisperModelManifest.File(path: "config.json", sha256: WhisperModelStore.sha256(Data("expected".utf8)), bytes: 8)
        let store = WhisperModelStore(root: root, transport: transport(Data("tampered".utf8), counter: RequestCounterBox()))
        do {
            try await store.ensureFiles(model: [file], tokenizer: [])
            XCTFail("a file that does not match its hash was accepted")
        } catch {
            XCTAssertEqual(error as? WhisperModelStore.StoreError, .hashMismatch("config.json"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.modelFolder.appending(path: "config.json").path))
    }

    func testAMatchingFileIsKeptAndNotDownloadedAgain() async throws {
        let root = temporaryRoot()
        let body = Data("expected".utf8)
        let file = WhisperModelManifest.File(path: "config.json", sha256: WhisperModelStore.sha256(body), bytes: body.count)
        let counter = RequestCounterBox()
        let store = WhisperModelStore(root: root, transport: transport(body, counter: counter))
        try await store.ensureFiles(model: [file], tokenizer: [])
        try await store.ensureFiles(model: [file], tokenizer: [])
        XCTAssertEqual(counter.value, 1, "a file already checked was downloaded again")
        XCTAssertTrue(WhisperModelStore.matches(store.modelFolder.appending(path: "config.json"), file))
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testEveryDownloadNamesItsPinnedCommit() {
        for file in WhisperModelManifest.modelFiles {
            let url = WhisperModelManifest.modelURL(file)?.absoluteString ?? ""
            XCTAssertTrue(url.contains("/resolve/\(WhisperModelManifest.modelCommit)/"), url)
        }
        for file in WhisperModelManifest.tokenizerFiles {
            let url = WhisperModelManifest.tokenizerURL(file)?.absoluteString ?? ""
            XCTAssertTrue(url.contains("/resolve/\(WhisperModelManifest.tokenizerCommit)/"), url)
        }
        XCTAssertTrue((WhisperModelManifest.modelFiles + WhisperModelManifest.tokenizerFiles).allSatisfy { $0.sha256.count == 64 })
    }
}

/// A request count a `@Sendable` transport can bump.
final class RequestCounterBox: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)

    var value: Int { count.withLock { $0 } }

    func increment() {
        count.withLock { $0 += 1 }
    }
}
