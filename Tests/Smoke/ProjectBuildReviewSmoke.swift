import Darwin
import Foundation

@objc private protocol ProjectFixtureMove {
    @objc(moveItemAtURL:toURL:error:) func moveFixture(_ reference: NSURL, to target: NSURL) throws
}

@main enum ProjectBuildReviewSmoke {
    static func main() throws {
        let fm = FileManager.default
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let root = directory.appendingPathComponent("Project", isDirectory: true)
        let old = Date(timeIntervalSinceNow: -200_000)
        let zip = Data([0x50,0x4b,0x03,0x04] + Array(repeating: 0, count: 4096))
        func put(_ path: String, _ bytes: Data = zip, age: Bool = true) throws -> URL {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
            if age { try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path) }
            return url
        }
        let selected = try put("dist/appliance.zip")
        _ = try put("build/cache.zip")
        _ = try put("packages/sim/artifacts/good.zip")
        _ = try put("dist/active.zip", age: false)
        _ = try put("dist/unknown.zip", Data(repeating: 1, count: 4096))
        let stillOpen = try put("artifacts/open.zip")
        let handle = try FileHandle(forWritingTo: stillOpen)
        defer { try? handle.close() }
        let hard = try put("artifacts/hard.zip")
        try fm.linkItem(at: hard, to: directory.appendingPathComponent("linked"))
        for path in ["docs/diagram.zip","dist/model.zip","dist/scripts/run.zip","out/summary.md","out/report.zip",
                     "out/weights/model.tar","build/notes.log","build/test.sh","dist/Models.gguf","bin/installer.zip"] { _ = try put(path) }
        let target = directory.appendingPathComponent("outside")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try zip.write(to: target.appendingPathComponent("private.zip"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("out/external"), withDestinationURL: target)
        var review = ProjectBuildReview()
        review.minimum = 1024
        review.rootAllowed = { $0.path == root.path }
        review.locality = CareLocality(home: directory, readFlag: { _ in false })
        let report = try review.scan(root)
        let byPath = Dictionary(uniqueKeysWithValues: report.items.map { ($0.relative, $0) })
        precondition(Set(byPath.keys) == ["dist/appliance.zip","build/cache.zip","packages/sim/artifacts/good.zip","dist/active.zip",
                                             "dist/unknown.zip","artifacts/open.zip","artifacts/hard.zip"], "\(byPath.keys)")
        precondition(byPath["dist/appliance.zip"]?.status == nil)
        precondition(byPath["artifacts/open.zip"]?.status == "文件正在使用", "native open-refs: \(String(describing: byPath["artifacts/open.zip"]?.status))")
        for blocked in ["dist/active.zip","dist/unknown.zip","artifacts/hard.zip"] { precondition(byPath[blocked]?.status != nil) }
        var fakeTrash = [String]()
        func sink(_ ref: NSURL) throws {
            precondition(ref.absoluteString?.contains("/.file/id=") == true)
            try (fm as AnyObject).moveFixture!(ref, to: directory.appendingPathComponent("recovered-" + UUID().uuidString) as NSURL)
            fakeTrash.append("moved")
        }
        precondition(review.recycle(report, ids: [], sink: sink).isEmpty)
        let denied = review.recycle(report, ids: ["artifacts/open.zip","dist/unknown.zip","artifacts/hard.zip"], sink: sink)
        precondition(denied.count == 3 && denied.allSatisfy { !$0.moved } && fakeTrash.isEmpty)
        // Same pathname, replacement inode; modified data; a swapped ancestor.
        try fm.moveItem(at: selected, to: directory.appendingPathComponent("original"))
        _ = try put("dist/appliance.zip")
        let modified = root.appendingPathComponent("build/cache.zip")
        try Data([0xff]).write(to: modified)
        let pkg = root.appendingPathComponent("packages/sim/artifacts")
        let renamed = directory.appendingPathComponent("parked")
        try fm.moveItem(at: pkg, to: renamed)
        try fm.createSymbolicLink(at: pkg, withDestinationURL: renamed)
        let stale = review.recycle(report, ids: ["dist/appliance.zip","build/cache.zip","packages/sim/artifacts/good.zip"], sink: sink)
        precondition(stale.allSatisfy { !$0.moved } && fakeTrash.isEmpty)
        let fresh = try review.scan(root)
        var race = review
        var calls = 0
        race.inUse = { _ in calls += 1; return calls > 1 }
        let lastMoment = race.recycle(fresh, ids: ["dist/appliance.zip"], sink: sink)
        precondition(lastMoment.first?.moved == false && calls == 2 && fakeTrash.isEmpty)
        let ok = review.recycle(fresh, ids: ["dist/appliance.zip"], sink: sink)
        precondition(ok.first?.moved == true && fakeTrash.count == 1, "\(ok)")
        var limited = review
        limited.maxEntries = 1
        let partial = try limited.scan(root)
        precondition(partial.partial)
        print("PASS: project-scope archives, format signatures, exclusions, OS open references, default empty selection, links, inode replacement, late activity and one recoverable mock move")
    }
}
