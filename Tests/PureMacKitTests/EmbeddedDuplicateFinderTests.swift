import Foundation
import XCTest
@testable import PureMacKit

final class EmbeddedDuplicateFinderTests: XCTestCase {
    @MainActor
    func testDuplicateToolScansOnlyMatchingContentsWithoutSelectingFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let payload = Data("first".utf8)
        let inputs = ["first.txt": payload, "another.txt": payload, "different.txt": Data("other".utf8)]
        for (filename, bytes) in inputs {
            try bytes.write(to: folder.appendingPathComponent(filename))
        }

        let model = PureMacToolSession.shared.duplicateFinder
        XCTAssertTrue(PureMacToolSession.supports("duplicates"))
        model.startScan(folder)
        await model.scanTask?.value

        XCTAssertEqual(model.state, .finished)
        let result = try XCTUnwrap(model.result)
        XCTAssertEqual(result.filesInspected, 3)
        XCTAssertEqual(result.groups.count, 1)
        let group = try XCTUnwrap(result.groups.first)
        XCTAssertEqual(Set(group.files.map { $0.url.lastPathComponent }), ["first.txt", "another.txt"])
        XCTAssertEqual(result.reclaimableSize, Int64(payload.count))
        XCTAssertTrue(model.selectedIDs.isEmpty)
        for (filename, bytes) in inputs {
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(filename)), bytes)
        }
    }
}
