import AppKit
import Darwin
import Security

/// Public destinations only. Project contents stay with the official migration workflow.
enum ClaudeScienceMigration {
    static let workspace = URL(string: "https://claude.ai/science")!
    static let transfer = URL(string: "https://claude.ai/move-claude-science")!
    static let guide = URL(string: "https://claude.com/docs/claude-science/migration-faq")!

    struct Desktop {
        let app: URL?
        let running: Bool
        let orgs: URL?
    }

    static func inspect(home: URL, applications: [URL], running: [URL], verify: (URL) -> Bool = signedScience) -> Desktop {
        let name = "Claude Science.app"
        // A running application outside the usual install roots is discoverable too.
        let candidates = running.filter { $0.lastPathComponent == name } + applications.map { $0.appendingPathComponent(name) }
        let app = candidates.first(where: verify)
        return Desktop(app: app, running: app.map { url in running.contains { $0.standardizedFileURL.path == url.standardizedFileURL.path } } ?? false,
                       orgs: projectFolder(home.appendingPathComponent(".claude-science")))
    }

    static func projectFolder(_ selected: URL) -> URL? {
        guard selected.isFileURL else { return nil }
        let orgs = selected.lastPathComponent == "orgs" ? selected : selected.appendingPathComponent("orgs")
        let parts = orgs.pathComponents
        guard parts.first == "/", !parts.contains(".."), !parts.contains(".") else { return nil }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open("/", flags)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        for component in parts.dropFirst() {
            let next = openat(fd, component, flags)
            guard next >= 0 else { return nil }
            close(fd)
            fd = next
        }
        return orgs
    }

    static func signedScience(_ url: URL) -> Bool {
        guard let bundle = Bundle(url: url), url.lastPathComponent == "Claude Science.app",
              [bundle.object(forInfoDictionaryKey: "CFBundleName"), bundle.object(forInfoDictionaryKey: "CFBundleDisplayName")]
                .contains(where: { ($0 as? String) == "Claude Science" }) else { return false }
        var code: SecStaticCode?, requirement: SecRequirement?
        let team = #"anchor apple generic and certificate leaf[subject.OU] = "Q6L2SF6YDW""#
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(team as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
    }
}
