import Foundation

@main struct PrivacyReviewSmoke {
    static func main() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("luma-privacy-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let document = folder.appendingPathComponent("Selected.txt")
        let source = folder.appendingPathComponent("version.txt")
        let contents = Data("user's current synthetic text".utf8)
        try contents.write(to: document)
        try Data("first synthetic text".utf8).write(to: source)
        func addVersion() throws -> NSFileVersion {
            var error: NSError?
            var result: Result<NSFileVersion, Error>?
            NSFileCoordinator().coordinate(writingItemAt: document, options: [], error: &error) { target in
                result = Result { try NSFileVersion.addOfItem(at: target, withContentsOf: source) }
            }
            if let error { throw error }
            guard let result else { throw CareFailure("Fixture coordination failed.") }
            return try result.get()
        }
        let first = try addVersion()
        try Data("second synthetic text".utf8).write(to: source)
        let second = try addVersion()
        let read = try DeskDocumentVersions.inspect(document)
        guard let chosen = read.rows.first(where: { $0.version.isEqual(first) }),
              read.rows.contains(where: { $0.version.isEqual(second) }) else {
            throw CareFailure("Fixture missing native local versions.")
        }
        try DeskDocumentVersions.remove(chosen)
        let after = try DeskDocumentVersions.inspect(document)
        precondition(!after.rows.contains(where: { $0.version.isEqual(first) }))
        precondition(after.rows.contains(where: { $0.version.isEqual(second) }))
        let verifiedContents = try Data(contentsOf: document)
        precondition(verifiedContents == contents)
        let stale = after.rows.first!
        try Data("updated by another app".utf8).write(to: document, options: .atomic)
        do { try DeskDocumentVersions.remove(stale); preconditionFailure("stale identity") } catch {}
        let alias = folder.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: document)
        do { _ = try DeskDocumentVersions.inspect(alias); preconditionFailure("followed symlink") } catch {}
        print("PASS actual NSFileVersion selected removal preserves current contents and sibling revision; replaced files and symlinks rejected")
        try verifyWiFi()
    }

    static func verifyWiFi() throws {
        let a = Data("Studio A".utf8), b = Data("Project café".utf8)
        func state(_ entries: [Data], _ current: DeskWiFi.Connection, _ all: Bool = true) -> DeskWiFi.Snapshot {
            .init(device: "en9", profiles: entries, connection: current, complete: all)
        }
        let before = state([a, b], .connected(a))
        precondition(!before.removable(a) && before.removable(b))
        precondition(!state([a,b], .unknown).removable(b))
        precondition(!state([a,b], .off, false).removable(b))
        precondition(!state([b,b], .off).removable(b))
        precondition(!state([b, Data("PROJECT CAFE".utf8)], .off).removable(b))
        precondition(DeskWiFi.safeName(Data("-removeall".utf8)) == nil && DeskWiFi.safeName(Data([0xff,0x00])) == nil)
        var snapshots = [before, state([a], .connected(a))]
        var call = [String]()
        try DeskWiFi.forget(b, from: before, state: { snapshots.removeFirst() }, forgetOne: { call = [$0, $1] })
        precondition(call == ["en9","Project café"] && snapshots.isEmpty)
        do {
            try DeskWiFi.forget(b, from: before, state: { state([a,b], .connected(b)) },
                                forgetOne: { _,_ in preconditionFailure("active network") })
            preconditionFailure("connection race")
        } catch {}
        do {
            try DeskWiFi.forget(b, from: before, state: { before }, forgetOne: { _,_ in })
            preconditionFailure("unconfirmed removal")
        } catch {}
        print("PASS synthetic Wi-Fi single-target removal, concurrent association, redaction, duplicates, ambiguous identity and verification; no system network changes")
    }
}
