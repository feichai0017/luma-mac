#if STORE_SMOKE
import Foundation

enum StoreSmoke {
    static func run(outside: URL) -> Int32 {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("luma-qa-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let contents = Data("Luma duplicate fixture".utf8)
            try contents.write(to: root.appendingPathComponent("first.txt"))
            try contents.write(to: root.appendingPathComponent("second.txt"))
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("outside-link"), withDestinationURL: outside)
            let result = try CareFiles.scan(root, restrictRoot: false)
            guard result.filesChecked == 2, result.duplicates.count == 1, result.duplicates[0].copies.count == 1 else {
                print("FAIL: duplicate analysis in sandbox container"); return 1
            }
            do {
                _ = try Data(contentsOf: outside)
                print("FAIL: read an unselected external fixture"); return 1
            } catch {
                guard (error as NSError).domain == NSCocoaErrorDomain, (error as NSError).code == NSFileReadNoPermissionError else { throw error }
            }
            print("PASS: duplicate scan in container and access denied for an unselected external fixture")
            return 0
        } catch {
            print("FAIL: " + error.localizedDescription); return 1
        }
    }
}
#endif
