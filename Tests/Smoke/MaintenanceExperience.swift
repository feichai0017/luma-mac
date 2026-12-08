import AppKit
import SwiftUI
@testable import DailyMac

@main
struct MaintenanceExperience {
    struct Incomplete: Error { let step: String }

    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        app.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent("luma-review-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let data = Data((0..<12_288).map { UInt8($0 % 239) })
        let old = Date(timeIntervalSinceNow: -4 * 86_400)
        func fixture(_ relative: String) throws -> URL {
            let folder = root.appendingPathComponent("Library/Application Support/" + relative)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("fixture.bin")
            try data.write(to: file)
            for url in [file, folder] { try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path) }
            return file
        }
        let target = try fixture("Codex/GPUCache"), sibling = try fixture("Claude/GPUCache")
        let domain = "org.lumaworkbench.fixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        var reader = AgentArtifactScanner(home: root, retention: AgentRetentionSettings(defaults: defaults))
        reader.includeSystem = false
        reader.activity = { AgentDesktopActivity() }
        let scanner = reader
        let journal = AgentCleanupJournal(directory: root.appendingPathComponent("journal"))
        let snapshot = try MaintenanceReview.scan(product: "codex", scanner: scanner)
        guard let row = snapshot.candidates.first, snapshot.candidates.count == 1,
              let link = URL(string: snapshot.report.nextAction).flatMap(MaintenanceReviewLink.init) else {
            throw Incomplete(step: "Fixture fingerprint " + snapshot.report.nextAction + " " + snapshot.artifacts.map { $0.state.rawValue + ":" + String($0.allocatedBytes) }.joined(separator: ","))
        }
        let stale = MaintenanceReviewLink(product: "codex", revision: String(repeating: "0", count: 64))
        let view = MaintenanceReviewView(handoff: stale, loadSnapshot: { try MaintenanceReview.scan(product: $0, scanner: scanner) },
                                        scanner: scanner, journal: journal)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 720),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ScrollView { view.padding() }.preferredColorScheme(.dark).defaultAppStorage(defaults))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func element(_ id: String) -> AnyObject? {
            var pending: [AnyObject] = [window] + window.sheets, seen = Set<ObjectIdentifier>()
            while let item = pending.popLast() {
                guard seen.insert(ObjectIdentifier(item)).inserted else { continue }
                if item.accessibilityIdentifier?() == id { return item }
                if let children = item.accessibilityChildren?() as? [NSObject] { pending += children }
            }
            return nil
        }
        func wait(_ step: String, _ ready: () -> Bool) throws {
            let deadline = Date(timeIntervalSinceNow: 8)
            repeat {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                if ready() { return }
            } while Date() < deadline
            throw Incomplete(step: step)
        }
        func press(_ id: String) throws {
            try wait(id) { element(id) != nil }
            guard element(id)?.accessibilityPerformPress?() == true else { throw Incomplete(step: "Press " + id) }
        }
        func phases(_ revision: String) throws -> [String: Int] {
            let raw = try AgentMaintenanceQuery.cleanupResult(revision: revision, journal: journal)
            guard let obj = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
                  obj["partial"] as? Bool == false, let phases = obj["recordedPhases"] as? [String: Int],
                  !String(decoding: raw, as: UTF8.self).contains(root.path) else { throw Incomplete(step: "Private receipt") }
            return phases
        }
        try press("review.product.codex")
        let toggle = "review.select." + row.id
        try wait("stale review blocked") { element(toggle)?.isAccessibilityEnabled?() == false }
        try press("review.acceptCurrent")
        try wait("current scope, empty selection") {
            element(toggle)?.isAccessibilityEnabled?() == true && element("review.confirmSelection") == nil && element("review.product.claude") == nil
        }
        try press(toggle)
        try press("review.confirmSelection")
        try press("review.cancel")
        try wait("cancel sheet") { window.sheets.isEmpty }
        guard try Data(contentsOf: target) == data, try phases(link.revision).isEmpty else { throw Incomplete(step: "Cancel changed state") }
        try press("review.confirmSelection")
        try press("review.move")
        try wait("move and record") { !fm.fileExists(atPath: target.path) && (try? phases(link.revision)) == ["trashed": 1] }
        guard try Data(contentsOf: sibling) == data else { throw Incomplete(step: "Scope leaked") }
        let saved = try journal.history().rows.first!
        try press("recovery.open")
        try press("recovery.restore." + saved.id.uuidString)
        try wait("restore with original bytes") { (try? Data(contentsOf: target)) == data && (try? phases(link.revision)) == ["restored": 1] }
        try press("recovery.done")
        try wait("return to review") { window.sheets.isEmpty && element("review.product.codex") != nil }
        print("PASS native Mac controls: scoped stale handoff, empty selection, cancel, system Trash, private receipt, restore and untouched sibling")
    }
}
