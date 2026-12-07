import Darwin
import Foundation

@main struct BrokenLoginSmoke {
    static func main() throws {
        let fs = FileManager.default
        let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let home = base.appending(path: "home"), scanner = BrokenLoginItems(home: home)
        let folder = home.appending(path: "Library/LaunchAgents"), trash = base.appending(path: "fixture-trash")
        try fs.createDirectory(at: folder, withIntermediateDirectories: true)
        try fs.createDirectory(at: trash, withIntermediateDirectories: true)
        let missing = base.appending(path: "not-installed/tool").path, added = base.appending(path: "tool")
        let working = base.appending(path: "existing")
        try Data("fixture".utf8).write(to: working); precondition(chmod(working.path, 0o700) == 0)
        func job(_ file: String, _ entries: [String: Any]) throws {
            var plist = entries; if plist["Label"] == nil { plist["Label"] = "org.fixture." + file }
            try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
                .write(to: folder.appendingPathComponent(file + ".plist"))
        }
        func rows() throws -> [String: BrokenLoginItems.Row] {
            Dictionary(uniqueKeysWithValues: try scanner.scan().rows.map { ($0.file, $0) })
        }
        func denied(_ action: () throws -> Void) { do { try action(); preconditionFailure("Unsafe removal succeeded") } catch {} }
        try job("missing", ["Program": missing])
        try job("path", ["ProgramArguments": ["sync", "file"]])
        try job("script", ["ProgramArguments": ["/bin/sh", "-c", missing]])
        try job("live", ["Program": working.path, "ProgramArguments": [missing]])
        try job("repairs", ["Program": added.path])
        try job("com.apple.protected", ["Program": missing])
        try job("outside", ["Program": "/Volumes/DetachedDrive/org.vendor/missing"])
        try job("chroot", ["Program": missing, "RootDirectory": "/elsewhere"])
        try job("invalid", ["Program": 42, "ProgramArguments": [missing]])
        try fs.createSymbolicLink(at: folder.appending(path: "symlink.plist"), withDestinationURL: folder.appending(path: "missing.plist"))
        let original = try rows()
        for unknown in ["path", "script", "com.apple.protected", "outside", "chroot", "invalid", "symlink"] {
            precondition(original[unknown + ".plist"]?.status == .unknown)
        }
        precondition(original["live.plist"]?.status == .exists && original["missing.plist"]?.status == .missing, String(describing: original["live.plist"]) + " / " + String(describing: original["missing.plist"]))
        let stale = original["repairs.plist"]!
        try Data("restored executable".utf8).write(to: added); precondition(chmod(added.path, 0o700) == 0)
        denied { _ = try scanner.trash(stale, mover: { _ in preconditionFailure("Moved stale scan") }) }
        let approved = original["missing.plist"]!
        let path = folder.appending(path: "missing.plist")
        let saved = base.appending(path: "before.plist")
        try fs.moveItem(at: path, to: saved); try job("missing", ["Program": missing])
        denied { _ = try scanner.trash(approved, mover: { _ in preconditionFailure("Moved stale scan") }) }
        try fs.removeItem(at: path); try fs.moveItem(at: saved, to: path)
        try job("missing", ["Program": missing, "KeepAlive": true])
        denied { _ = try scanner.trash(approved, mover: { _ in preconditionFailure("Changed content") }) }
        try fs.linkItem(at: path, to: base.appending(path: "hard.plist"))
        let linked = try rows()["missing.plist"]!
        precondition(linked.status == .unknown)
        try fs.removeItem(at: base.appending(path: "hard.plist"))
        // A directory swap between preview and the final check must leave both directories alone.
        let ready = try rows()["missing.plist"]!
        let old = home.appending(path: "Library/Saved")
        try fs.moveItem(at: folder, to: old); try fs.createDirectory(at: folder, withIntermediateDirectories: false)
        try job("missing", ["Program": missing])
        denied { _ = try scanner.trash(ready, mover: { _ in preconditionFailure("Changed parent") }) }
        try fs.removeItem(at: folder); try fs.moveItem(at: old, to: folder)
        let contents = try Data(contentsOf: path)
        try Data("sentinel".utf8).write(to: trash.appendingPathComponent("missing.plist"))
        let moved = try scanner.trash(try rows()["missing.plist"]!) { ref in
            guard let url = CFURLCreateFilePathURL(nil, ref as CFURL, nil)?.takeRetainedValue() else { preconditionFailure("Lost file reference") }
            let dest = trash.appendingPathComponent("missing 2.plist")
            try fs.moveItem(at: url as URL, to: dest); return dest
        }!
        let actual = try Data(contentsOf: moved), sentinel = try Data(contentsOf: trash.appendingPathComponent("missing.plist"))
        precondition(!fs.fileExists(atPath: path.path) && actual == contents && sentinel == Data("sentinel".utf8))
        let suspicious = base.appending(path: "differentHome/Library")
        try fs.createDirectory(at: suspicious, withIntermediateDirectories: true)
        try fs.createSymbolicLink(at: suspicious.appending(path: "LaunchAgents"), withDestinationURL: folder)
        denied { _ = try BrokenLoginItems(home: suspicious.deletingLastPathComponent()).scan() }
        if CommandLine.arguments.count == 3 {
            let volume = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            let localHome = volume.appending(path: "someone"), actual = BrokenLoginItems(home: localHome)
            try fs.createDirectory(at: actual.folder, withIntermediateDirectories: true)
            let doc = actual.folder.appending(path: "native.plist")
            try PropertyListSerialization.data(fromPropertyList: ["Label":"fixture.local", "Program":missing], format: .binary, options: 0).write(to: doc)
            guard let row = try actual.scan().rows.first, let returned = try actual.trash(row) else { preconditionFailure("Expected Finder destination") }
            var a = stat(), b = stat()
            precondition(stat(volume.path, &a) == 0 && stat(returned.path, &b) == 0 && a.st_dev == b.st_dev && !fs.fileExists(atPath: doc.path))
            print("PASS genuine Finder Trash on isolated HFS+ volume; returned the selected plist's file identity.")
        }
        print("PASS user-only launchd plists, missing absolute target, PATH and interpreter exclusions, restored executable, inode/content/parent races, symbolic and hard links, single no-replace Trash move.")
    }
}
