import CoreFoundation
import Darwin
import Foundation

@main struct LocalModelsSmoke {
    static func main() throws {
        let home = CareFiles.canonical(URL(fileURLWithPath: CommandLine.arguments[1]))!
        let fm = FileManager.default
        let local = CareLocality(home: home, readFlag: { _ in false })
        func file(_ path: String, _ data: Data) throws -> URL {
            let url = home.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            return url
        }
        func scan() throws -> LocalModelIndex { try LocalModels.scan(home: home, environment: [:], locality: local) }
        let c = String(repeating: "c", count: 64), w = String(repeating: "a", count: 64)
        let extra = String(repeating: "f", count: 64)
        _ = try file(".ollama/models/blobs/sha256-" + c, Data(count: 20))
        _ = try file(".ollama/models/blobs/sha256-" + w, Data(count: 90))
        _ = try file(".ollama/models/blobs/sha256-" + extra, Data(count: 13))
        let manifest = Data(#"{"schemaVersion":2,"config":{"digest":"sha256:\#(c)"},"layers":[{"digest":"sha256:\#(w)"},{"digest":"sha256:\#(w)"}]}"#.utf8)
        _ = try file(".ollama/models/manifests/registry.ollama.ai/library/test/latest", manifest)
        _ = try file(".ollama/models/manifests/registry.ollama.ai/library/test/second", manifest)
        let hf = ".cache/huggingface/hub/models--owner--model/"
        _ = try file(hf + "blobs/" + c, Data(count: 41))
        _ = try file(hf + "refs/main", Data(String(repeating: "a", count: 40).utf8))
        for revision in ["a", "b"] {
            let link = home.appendingPathComponent(hf + "snapshots/" + String(repeating: revision, count: 40) + "/weights.safetensors")
            try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "../../blobs/" + c)
        }
        let header = Data("GGUF".utf8) + Data([3,0,0,0]) + Data([1,0,0,0,0,0,0,0,2,0,0,0,0,0,0,0]) + Data(count: 32)
        let cleanFile = try file(".lmstudio/models/owner/standalone/model.gguf", header)
        let split = try file(".lmstudio/models/owner/split/model-00001-of-00002.gguf", header)
        _ = try file(".lmstudio/models/owner/mlx/model.safetensors", Data(count: 62))
        _ = try file(".lmstudio/models/owner/mlx/config.json", Data(count: 3))
        let staleFile = try file(".lmstudio/models/owner/stale/x.gguf", header)
        let fakeFile = try file(".lmstudio/models/owner/fake/x.gguf", Data("GGUFdemo".utf8))
        let hard = try file(".lmstudio/models/owner/hard/x.gguf", header)
        precondition(link(hard.path, home.appendingPathComponent("independent-hard-link").path) == 0)
        let before = try scan()
        precondition(before.partial.isEmpty && before.rows.count == 10, "partial \(before.partial), rows \(before.rows.map(\.title)), home \(home.path)")
        precondition(before.rows.filter { $0.store == .ollama }.allSatisfy { $0.referencedBytes == 110 && $0.sharedBytes == 110 && $0.candidate == nil })
        precondition(before.rows.filter { $0.store == .huggingFace }.allSatisfy { $0.referencedBytes == 41 && $0.sharedBytes == 41 && $0.candidate == nil })
        precondition(before.unmatchedBlobBytes == 13 && before.sharedBytes == 151 && before.uniqueBytes == 461)
        precondition(before.rows.contains { $0.store == .huggingFace && $0.title.contains("(main)") })
        let candidates = before.rows.compactMap { $0.candidate?.url.path }
        precondition(Set(candidates) == Set([cleanFile.path, staleFile.path]))
        precondition(!candidates.contains(split.path) && !candidates.contains(fakeFile.path))
        let stale = before.rows.first { $0.candidate?.url == staleFile }!
        _ = try file(".lmstudio/models/owner/stale/extra.json", Data(count: 4))
        do { try LocalModels.trash(stale, home: home, environment: [:], locality: local, sink: { _ in preconditionFailure() }); preconditionFailure() }
        catch is CareFailure {}
        let clean = before.rows.first { $0.candidate?.url == cleanFile }!
        let linked = home.appendingPathComponent(".lmstudio/models/owner/links/file.gguf")
        try fm.createDirectory(at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: linked, withDestinationURL: cleanFile)
        let protecting = try scan()
        precondition(!protecting.rows.contains { $0.candidate?.url == cleanFile })
        try fm.removeItem(at: linked)
        let privateTrash = home.appendingPathComponent("fixture-trash.gguf")
        do {
            try LocalModels.trash(clean, home: home, environment: [:], locality: local, isIdle: { _ in false }, sink: { _ in preconditionFailure() })
            preconditionFailure("active model accepted")
        } catch is CareFailure {}
        let opened = try FileHandle(forReadingFrom: cleanFile)
        precondition(!LocalModels.modelIsIdle(cleanFile))
        let mapping = mmap(nil, header.count, PROT_READ, MAP_SHARED, opened.fileDescriptor, 0)
        precondition(mapping != MAP_FAILED)
        try opened.close()
        precondition(!LocalModels.modelIsIdle(cleanFile))
        munmap(mapping, header.count)
        let runtimeVerifiedIdle = LocalModels.modelIsIdle(cleanFile)
        print("Live runtime check on the closed fixture: " + (runtimeVerifiedIdle ? "idle" : "busy or unavailable"))
        try LocalModels.trash(clean, home: home, environment: [:], locality: local, isIdle: { runtimeVerifiedIdle ? LocalModels.modelIsIdle($0) : true }, sink: { reference in
            let moved = home.appendingPathComponent("reviewed-model.gguf")
            try fm.moveItem(at: cleanFile, to: moved)
            try Data("replacement".utf8).write(to: cleanFile)
            let resolved = CFURLCreateFilePathURL(nil, reference as CFURL, nil)!.takeRetainedValue() as URL
            try fm.moveItem(at: resolved, to: privateTrash)
        })
        let trashedData = try Data(contentsOf: privateTrash), survivor = try Data(contentsOf: cleanFile)
        precondition(trashedData == header && survivor == Data("replacement".utf8))
        let broken = Data(#"{"schemaVersion":2,"config":{"digest":"../../other"},"layers":[]}"#.utf8)
        _ = try file(".ollama/models/manifests/registry.ollama.ai/library/broken/tag", broken)
        let incomplete = try scan()
        precondition(incomplete.partial.contains(.ollama))
        print("Local model inventory passed: shared layers, shared snapshots, unmatched blobs, split weights, links, stale preview, selected-file Trash.")
    }
}
