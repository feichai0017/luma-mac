import Darwin
import Foundation

extension LocalModelsScanner {
    private struct Manifest: Decodable {
        struct Layer: Decodable { let digest: String }
        let schemaVersion: Int?
        let digest: String?
        let config: Layer?
        let layers: [Layer]?
        let manifests: [Manifest]?
    }

    private static func hex(_ name: String, lengths: [Int]) -> Bool {
        lengths.contains(name.utf8.count) && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
    }

    func ollama() throws {
        let root = configured("OLLAMA_MODELS", default: home.appendingPathComponent(".ollama/models"))
        let manifests = root.appendingPathComponent("manifests")
        let blobs = root.appendingPathComponent("blobs")
        for file in try entries(blobs, store: .ollama) where file.lastPathComponent.hasPrefix("sha256-") {
            if Self.hex(String(file.lastPathComponent.dropFirst(7)), lengths: [64]), let s = CareStamp.read(file), s.isRegular, s.isOnline {
                self.blobs[ModelFileID(device: s.device, inode: s.inode)] = s.size
            }
        }
        func parse(_ file: URL, stamp: CareStamp) -> Manifest? {
            guard (1...262_144).contains(stamp.size), Int(stamp.size) <= manifestBudget else { partial.insert(.ollama); return nil }
            manifestBudget -= Int(stamp.size)
            guard let data = read(file, stamp: stamp, maxBytes: Int(stamp.size)), data.count == Int(stamp.size),
                  let result = try? JSONDecoder().decode(Manifest.self, from: data) else { partial.insert(.ollama); return nil }
            return result
        }
        func blob(_ digest: String) -> (URL, CareStamp)? {
            guard digest.hasPrefix("sha256:"), Self.hex(String(digest.dropFirst(7)), lengths: [64]) else { partial.insert(.ollama); return nil }
            let file = blobs.appendingPathComponent("sha256-" + digest.dropFirst(7))
            guard CareFiles.canonical(file)?.path == file.path, let s = CareStamp.read(file), s.isRegular, s.isOnline else {
                partial.insert(.ollama); return nil
            }
            return (file, s)
        }
        func gather(_ manifest: Manifest, depth: Int, visited: inout Set<String>, draft: inout ModelDraft) throws {
            try Task.checkCancellation()
            guard depth < 8 else { partial.insert(.ollama); return }
            if let digest = manifest.digest {
                guard visited.insert(digest).inserted, let (file, s) = blob(digest) else { return }
                draft.add(s)
                if let child = parse(file, stamp: s) { try gather(child, depth: depth + 1, visited: &visited, draft: &draft) }
                return
            }
            guard manifest.schemaVersion == 2 || depth > 0, manifest.config != nil || manifest.manifests != nil else {
                partial.insert(.ollama); return
            }
            for layer in (manifest.config.map { [$0] } ?? []) + (manifest.layers ?? []) {
                if let (_, s) = blob(layer.digest) { draft.add(s) }
            }
            for child in manifest.manifests ?? [] { try gather(child, depth: depth + 1, visited: &visited, draft: &draft) }
        }
        try walk(manifests, store: .ollama) { file, stamp in
            let parts = file.pathComponents.dropFirst(manifests.pathComponents.count)
            guard parts.count >= 3, !parts.contains(where: { $0.hasPrefix(".") }) else { return }
            let tag = parts.last ?? ""
            var draft = ModelDraft(store: .ollama, name: parts.dropLast().joined(separator: "/") + ":" + tag, url: file,
                                   reason: "标签的配置和各层由 Ollama 的内容寻址仓库管理。")
            var seen = Set<String>()
            if stamp.isRegular, let manifest = parse(file, stamp: stamp) {
                try gather(manifest, depth: 0, visited: &seen, draft: &draft)
            } else if stamp.mode & S_IFMT == S_IFLNK {
                rememberLink(file)
                let actual = CareFiles.canonical(file) ?? file
                if actual.deletingLastPathComponent().path == blobs.path, actual.lastPathComponent.hasPrefix("sha256-"),
                   Self.hex(String(actual.lastPathComponent.dropFirst(7)), lengths: [64]),
                   let s = CareStamp.read(actual), let manifest = parse(actual, stamp: s) {
                    draft.add(s)
                    try gather(manifest, depth: 0, visited: &seen, draft: &draft)
                } else { partial.insert(.ollama) }
            } else { partial.insert(.ollama) }
            drafts.append(draft)
        }
    }

    func huggingFace() throws {
        let fallback = configured("HF_HOME", default: home.appendingPathComponent(".cache/huggingface")).appendingPathComponent("hub")
        let root = configured("HF_HUB_CACHE", default: configured("HUGGINGFACE_HUB_CACHE", default: fallback))
        for repo in try entries(root, store: .huggingFace) where repo.lastPathComponent.hasPrefix("models--") {
            let blobs = repo.appendingPathComponent("blobs")
            for file in try entries(blobs, store: .huggingFace) {
                if Self.hex(file.lastPathComponent, lengths: [40, 64]), let s = CareStamp.read(file), s.isRegular, s.isOnline {
                    self.blobs[ModelFileID(device: s.device, inode: s.inode)] = s.size
                }
            }
            let snapshots = repo.appendingPathComponent("snapshots")
            let repoName = repo.lastPathComponent.dropFirst(8).replacingOccurrences(of: "--", with: "/")
            let refs = repo.appendingPathComponent("refs")
            var branchNames: [String: [String]] = [:]
            try walk(refs, store: .huggingFace) { file, s in
                if s.mode & S_IFMT == S_IFLNK { rememberLink(file); return }
                guard s.isRegular, (40...80).contains(s.size), let raw = read(file, stamp: s, maxBytes: 80),
                      let revision = String(data: raw, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      Self.hex(revision, lengths: [40, 64]) else { return }
                let name = file.pathComponents.dropFirst(refs.pathComponents.count).joined(separator: "/")
                branchNames[revision, default: []].append(name)
            }
            for snapshot in try entries(snapshots, store: .huggingFace) {
                let revision = snapshot.lastPathComponent
                if CareStamp.read(snapshot).map({ $0.mode & S_IFMT == S_IFLNK }) == true { rememberLink(snapshot); partial.insert(.huggingFace); continue }
                let labels = (branchNames[revision] ?? []).sorted().prefix(3)
                let name = repoName + " · " + revision.prefix(9) + (labels.isEmpty ? "" : " (" + labels.joined(separator: ", ") + ")")
                guard Self.hex(revision, lengths: [40, 64]), CareStamp.read(snapshot)?.isDirectory == true else { continue }
                var draft = ModelDraft(store: .huggingFace, name: name, url: snapshot,
                                       reason: "快照按修订版引用仓库中的 blobs；分支和其他修订可能共用相同文件。")
                try walk(snapshot, store: .huggingFace) { file, stamp in
                    if stamp.isRegular { draft.add(stamp); return }
                    guard stamp.mode & S_IFMT == S_IFLNK else { return }
                    let target = CareFiles.canonical(file) ?? file
                    if target.deletingLastPathComponent().path == blobs.path,
                       Self.hex(target.lastPathComponent, lengths: [40, 64]), let s = CareStamp.read(target), s.isRegular, s.isOnline {
                        draft.add(s)
                    } else { rememberLink(file); partial.insert(.huggingFace) }
                }
                drafts.append(draft)
            }
        }
    }

    func lmStudio() throws {
        for path in [".lmstudio/models", ".cache/lm-studio/models"] {
            let root = home.appendingPathComponent(path)
            for publisher in try entries(root, store: .lmStudio) {
                guard let stamp = CareStamp.read(publisher) else { partial.insert(.lmStudio); continue }
                if stamp.mode & S_IFMT == S_IFLNK { rememberLink(publisher); continue }
                for repo in try entries(publisher, store: .lmStudio) {
                    if CareStamp.read(repo).map({ $0.mode & S_IFMT == S_IFLNK }) == true { rememberLink(repo); continue }
                    var draft = ModelDraft(store: .lmStudio, name: publisher.lastPathComponent + "/" + repo.lastPathComponent,
                                           url: repo, reason: "该模型目录包含分片、配套文件或外部链接。")
                    var files: [URL] = []
                    let children = try entries(repo, store: .lmStudio)
                    func collect(_ file: URL, _ stamp: CareStamp) {
                        if stamp.mode & S_IFMT == S_IFLNK { rememberLink(file); return }
                        let ext = file.pathExtension.lowercased()
                        if stamp.isRegular, ["gguf", "safetensors", "bin"].contains(ext) { files.append(file) }
                        draft.add(stamp)
                    }
                    for child in children {
                        guard let s = CareStamp.read(child) else { partial.insert(.lmStudio); continue }
                        if s.isDirectory { try walk(child, store: .lmStudio, process: collect) }
                        else { collect(child, s) }
                    }
                    if let file = files.first, files.count == 1, children.count == 1, file.pathExtension.lowercased() == "gguf",
                       !file.lastPathComponent.lowercased().contains("mmproj"), !file.lastPathComponent.lowercased().contains("lora"),
                       !file.lastPathComponent.lowercased().contains("adapter"),
                       file.lastPathComponent.range(of: #"-[0-9]+-of-[0-9]+"#, options: .regularExpression) == nil,
                       let stamp = CareStamp.read(file), careIsSingleOwned(file), let header = read(file, stamp: stamp, maxBytes: 24), isGGUF(header),
                       file.deletingLastPathComponent().path == repo.path {
                        draft.candidate = CareFile(url: file, stamp: stamp)
                        draft.reason = "此目录只有一个独立的本地 GGUF 文件。"
                    }
                    if !children.isEmpty, !files.isEmpty || children.contains(where: { $0.pathExtension.lowercased() == "gguf" }) { drafts.append(draft) }
                }
            }
        }
    }

    private func isGGUF(_ header: Data) -> Bool {
        guard header.count == 24, header.prefix(4) == Data("GGUF".utf8),
              [Data([2, 0, 0, 0]), Data([3, 0, 0, 0])].contains(header.subdata(in: 4..<8)) else { return false }
        let counts = header.withUnsafeBytes { bytes in
            (UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self)),
             UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: 16, as: UInt64.self)))
        }
        return (1...1_000_000).contains(counts.0) && (1...3_000_000).contains(counts.1)
    }

    private func careIsSingleOwned(_ file: URL) -> Bool {
        var s = stat()
        return lstat(file.path, &s) == 0 && s.st_uid == geteuid() && s.st_nlink == 1 && (s.st_flags & UInt32(SF_DATALESS)) == 0
    }
}
