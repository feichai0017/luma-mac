import Foundation

struct RemoteDuplicateGroup: Identifiable {
    struct Member: Identifiable {
        let id: String
        let path: String
    }
    let algorithm: String
    let digest: String
    let size: Int64
    let members: [Member]
    var id: String { "\(algorithm):\(digest):\(size)" }
}

struct RemoteDuplicateReport {
    let groups: [RemoteDuplicateGroup]
    let fingerprints: [RemoteDuplicateGroup]
    let inspected: Int
    let comparable: Int
    let partial: Bool

    private struct Entry: Decodable {
        let path: String, size: Int64, folder: Bool
        let id: String?, hashes: [String: String]?
        enum CodingKeys: String, CodingKey {
            case path = "Path", size = "Size", folder = "IsDir", id = "ID", hashes = "Hashes"
        }
    }
    private struct Key: Hashable {
        let algorithm: String, digest: String
        let size: Int64
    }

    static func parse(_ output: String, truncated: Bool, account: RemoteAccount) throws -> Self {
        let decoder = JSONDecoder()
        let data: [Entry]
        if truncated {
            data = output.split(separator: "\n", omittingEmptySubsequences: false).dropLast().compactMap { line in
                var clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if clean.hasSuffix(",") { clean.removeLast() }
                return try? decoder.decode(Entry.self, from: Data(clean.utf8))
            }
        } else { data = try decoder.decode([Entry].self, from: Data(output.utf8)) }
        let records = data.prefix(5_000)
        // The same backend object can be exposed through aliases or appear twice
        // in paged listings. A repeated ID is never counted as a second copy.
        let counts = Dictionary(grouping: records, by: { $0.id ?? "" }).mapValues(\.count)
        var grouped: [Key: [RemoteDuplicateGroup.Member]] = [:]
        var comparable = 0
        for row in records {
            guard !row.folder, row.size >= 0, validPath(row.path),
                  let id = row.id, !id.isEmpty, counts[id] == 1,
                  let key = strongKey(row, backend: account.type) else { continue }
            comparable += 1
            grouped[key, default: []].append(.init(id: id, path: row.path))
        }
        let fingerprints = grouped.map { key, members -> RemoteDuplicateGroup in
            return .init(algorithm: key.algorithm, digest: key.digest, size: key.size, members: members.sorted {
                if $0.path != $1.path { return $0.path < $1.path }
                return $0.id < $1.id
            })
        }.sorted {
            if $0.size != $1.size { return $0.size > $1.size }
            return $0.id < $1.id
        }
        return Self(groups: fingerprints.filter { $0.members.count > 1 }, fingerprints: fingerprints, inspected: records.count, comparable: comparable, partial: truncated || data.count > records.count)
    }

    static func validPath(_ path: String) -> Bool {
        guard !path.isEmpty, path.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func strongKey(_ row: Entry, backend: String) -> Key? {
        guard let hashes = row.hashes else { return nil }
        let accepted = backend == "dropbox" ? ["dropboxhash", "sha256", "sha512"] : ["sha256", "sha512"]
        for target in accepted {
            let candidates = hashes.filter { $0.key.replacingOccurrences(of: "-", with: "").lowercased() == target }
            guard candidates.count == 1, let digest = candidates.first?.value.lowercased(),
                  digest.utf8.count == (target == "sha512" ? 128 : 64),
                  digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { continue }
            let label = target == "dropboxhash" ? "DropboxHash" : target == "sha256" ? "SHA-256" : "SHA-512"
            return Key(algorithm: label, digest: digest, size: row.size)
        }
        return nil
    }

    static func googleFileURL(_ member: RemoteDuplicateGroup.Member, account: RemoteAccount) -> URL? {
        guard account.type == "drive", !member.id.isEmpty, member.id.utf8.count <= 256,
              member.id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        var link = URLComponents(string: "https://drive.google.com/open")
        link?.queryItems = [.init(name: "id", value: member.id)]
        return link?.url
    }
}

struct RemoteComparisonFolder {
    let account: RemoteAccount
    let components: [String]
    let report: RemoteDuplicateReport
    var location: String { account.name + ":" + components.joined(separator: "/") }

    func compare(with other: Self) -> [RemoteDuplicateGroup] {
        guard account.name != other.account.name else { return [] }
        let index = Dictionary(uniqueKeysWithValues: other.report.fingerprints.map { ($0.id, $0) })
        return report.fingerprints.compactMap { reference in
            guard let match = index[reference.id] else { return nil }
            // Two authorizations may expose the same shared Drive object.
            let shared = account.type == other.account.type ? Set(reference.members.map(\.id)).intersection(match.members.map(\.id)) : []
            func qualified(_ group: RemoteDuplicateGroup, in folder: Self) -> [RemoteDuplicateGroup.Member] {
                group.members.filter { !shared.contains($0.id) }.map {
                    .init(id: folder.account.name + ":" + $0.id,
                          path: folder.account.name + ":" + (folder.components + [$0.path]).joined(separator: "/"))
                }
            }
            let a = qualified(reference, in: self), b = qualified(match, in: other)
            guard !a.isEmpty, !b.isEmpty else { return nil }
            return .init(algorithm: reference.algorithm, digest: reference.digest, size: reference.size, members: a+b)
        }
    }
}
