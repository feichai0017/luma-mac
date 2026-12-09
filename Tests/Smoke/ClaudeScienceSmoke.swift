import AppKit
import SwiftUI
@testable import DailyMac

@main struct ClaudeScienceSmoke {
    struct Failure: Error { let step: String }

    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        app.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let port = UInt16(CommandLine.arguments[1])!
        let files = URL(fileURLWithPath: CommandLine.arguments[2])
        let key = "fixture-science"
        let notebook = ClaudeScienceNotebook.shared
        try native(port: port, key: key, notebook: notebook)
        let first = notebook.current
        let json = files.appendingPathComponent("research.json")
        try first.save(to: json)
        let saved = try Data(contentsOf: json)
        precondition(!String(decoding: saved, as: UTF8.self).contains(key))
        let permissions = try FileManager.default.attributesOfItem(atPath: json.path)[.posixPermissions] as? Int
        precondition(permissions == 0o600)
        do { try first.save(to: json); preconditionFailure("overwrote an existing file") } catch {}
        let copy = try ClaudeScienceSession.open(json)
        precondition(copy.id != first.id && copy.turns == first.turns)
        notebook.add(copy)
        notebook.close()
        precondition(notebook.current.id == first.id)
        notebook.reopen()
        precondition(notebook.current.id == copy.id)
        let invalid = files.appendingPathComponent("invalid.json")
        try Data("plain text".utf8).write(to: invalid)
        let reference = try ClaudeScienceSession.reference(invalid)
        precondition(reference == "plain text")
        do { _ = try ClaudeScienceSession.open(invalid); preconditionFailure("bad backup") } catch {}
        let link = files.appendingPathComponent("linked.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: json)
        do { _ = try ClaudeScienceSession.open(link); preconditionFailure("symlink accepted") } catch {}
        precondition(notebook.current.id == copy.id)

        func client(_ track: GatewayTrack) throws -> ClaudeScienceClient {
            try .init(base: "http://127.0.0.1:\(port)/v1", track: track, key: key, bearer: false)
        }
        let follow = try await client(.messages).message(model: "fixture-model", effort: .high, question: "follow up", history: copy.turns)
        precondition(follow.answer == "native result")
        let response = try await client(.responses).message(model: "fixture-model", effort: .medium, question: "response one", history: [])
        precondition(response.answer == "result two")
        let chat = try await client(.chat).message(model: "fixture-model", effort: .low, question: "chat one", history: [])
        precondition(chat.answer == "result three" && chat.incomplete)
        for model in ["redirect", "bad-reply"] {
            do {
                _ = try await client(.messages).message(model: model, effort: .standard, question: "blocked", history: [])
                preconditionFailure("invalid or redirected reply")
            } catch let issue as ClaudeScienceClient.Issue {
                precondition(!issue.localizedDescription.contains("private-output"))
            }
        }
        for route in ["http://example.invalid/v1", "https://host.invalid/v1?secret=1", "https://secret@host.invalid", "https://host.invalid/v1/messages"] {
            do {
                _ = try ClaudeScienceClient(base: route, track: .messages, key: key, bearer: false)
                preconditionFailure("unsafe endpoint")
            } catch ClaudeScienceClient.Issue.route {}
        }
        print("PASS personal session copy, isolated restore, undo close, scope and unsafe endpoint rejection")
    }

    @MainActor static func native(port: UInt16, key: String, notebook: ClaudeScienceNotebook) throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 712, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ScrollView {
            CPAConnectorView().padding(18)
        }.preferredColorScheme(.dark))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        func find(_ id: String, start: AnyObject? = nil, role: NSAccessibility.Role? = nil) -> AnyObject? {
            var pending: [AnyObject] = [start ?? window], visited = Set<ObjectIdentifier>()
            while let obj = pending.popLast() {
                guard visited.insert(ObjectIdentifier(obj)).inserted else { continue }
                if id == "cpa.science", obj.accessibilityRole?() == NSAccessibility.Role.disclosureTriangle,
                   obj.accessibilityLabel?() == "Claude Science · 研究工作区" { return obj }
                if let role {
                    if obj.accessibilityRole?() == role { return obj }
                } else if obj.accessibilityIdentifier?() == id { return obj }
                pending += obj.accessibilityChildren?() as? [NSObject] ?? []
            }
            return nil
        }
        func wait(_ name: String, _ ok: () -> Bool) throws {
            let until = Date(timeIntervalSinceNow: 6)
            repeat {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                if ok() { return }
            } while Date() < until
            throw Failure(step: name)
        }
        func fields(_ node: NSView) -> [NSTextField] {
            if let field = node as? NSTextField { return [field] }
            return node.subviews.flatMap(fields)
        }
        try wait("CPA native route") { find("cpa.catalog.port") != nil }
        for (placeholder, text) in [("端口", String(port)), ("CPA 客户端 API Key", key)] {
            guard let field = fields(window.contentView!).first(where: { $0.placeholderString == placeholder }),
                  window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else { throw Failure(step: placeholder) }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            window.makeFirstResponder(nil)
        }
        try wait("connection valid") { find("cpa.catalog.read")?.isAccessibilityEnabled?() == true }
        guard let disclosure = find("cpa.science") else { throw Failure(step: "science disclosure") }
        let triangle = find("", start: disclosure, role: .disclosureTriangle) ?? disclosure
        guard triangle.accessibilityPerformPress?() == true else { throw Failure(step: "open research") }
        try wait("workspace controls") { find("science.models") != nil && find("science.question") != nil }
        guard find("science.models")?.accessibilityPerformPress?() == true else { throw Failure(step: "read model catalog") }
        func textView(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, !(text.isFieldEditor) { return text }
            return view.subviews.compactMap(textView).first
        }
        guard let editor = textView(window.contentView!) else { throw Failure(step: "native question editor") }
        window.makeFirstResponder(editor)
        editor.insertText("first question", replacementRange: editor.selectedRange())
        try wait("send enabled") { find("science.send")?.isAccessibilityEnabled?() == true }
        guard find("science.send")?.accessibilityPerformPress?() == true else { throw Failure(step: "send") }
        try wait("native answer") { find("science.answer") != nil && notebook.current.turns.last?.answer == "native result" }
        precondition(notebook.current.turns.first?.model == "actual-returned-model")
        precondition(notebook.current.turns.first?.question == "first question")
        print("PASS CPA disclosure → real model catalog → native editor → submit → verified rendered response")
    }
}
