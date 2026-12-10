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
        try migrationAndMaterials(files)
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

    @MainActor static func migrationAndMaterials(_ files: URL) throws {
        let fm = FileManager.default
        let local = files.appendingPathComponent(".claude-science/orgs")
        let apps = files.appendingPathComponent("fixture-apps")
        let fake = apps.appendingPathComponent("Claude Science.app")
        try fm.createDirectory(at: local, withIntermediateDirectories: true)
        try fm.createDirectory(at: fake, withIntermediateDirectories: true)
        let empty = ClaudeScienceMigration.inspect(home: files, applications: [apps], running: [fake])
        precondition(empty.app == nil && !empty.running && empty.orgs?.path == local.path)
        let active = ClaudeScienceMigration.inspect(home: files, applications: [], running: [fake], verify: { $0.path == fake.path })
        precondition(active.app?.path == fake.path && active.running)
        let stopped = ClaudeScienceMigration.inspect(home: files, applications: [apps], running: [], verify: { $0.path == fake.path })
        precondition(stopped.app?.path == fake.path && !stopped.running)
        precondition(ClaudeScienceMigration.projectFolder(local)?.path == local.path)
        let alias = files.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: local.deletingLastPathComponent())
        precondition(ClaudeScienceMigration.projectFolder(alias) == nil)
        let missing = files.appendingPathComponent("unknown")
        precondition(ClaudeScienceMigration.projectFolder(missing) == nil)
        precondition(ClaudeScienceMigration.workspace.absoluteString == "https://claude.ai/science")
        precondition(ClaudeScienceMigration.transfer.absoluteString == "https://claude.ai/move-claude-science")

        let file = files.appendingPathComponent("exported.ipynb")
        let rows: [[String: Any]] = [
            ["cell_type":"markdown", "source":["measured ", "results"], "attachments":["ignored":"secret-attachment"]],
            ["cell_type":"code", "source":"chart(data)", "outputs":[["text":"secret-output"]]],
            ["cell_type":"raw", "source":"secret-raw"],
            ["cell_type":"code", "source":"bad\u{0}code"],
            ["cell_type":"markdown", "source":String(repeating:"x",count:100_000)]]
        func write(_ major: Int) throws {
            try JSONSerialization.data(withJSONObject: ["nbformat":major, "cells":rows,
                "metadata":["secret-metadata":true]] as [String:Any]).write(to:file)
        }
        try write(3)
        do { _ = try ClaudeScienceNotebookMaterial(file); preconditionFailure("obsolete notebook") } catch {}
        try write(4)
        let model = try ClaudeScienceNotebookMaterial(file)
        precondition(model.cells.map(\.id) == [0,1] && model.skipped == 3)
        precondition(model.cells[0].text == "measured results" && model.cells[1].isCode)
        let inserted = try model.adding(1,to:"draft")
        precondition(inserted.contains("chart(data)") && !inserted.contains("secret") && !inserted.contains("measured results"))
        do { _ = try model.adding(1,to: String(repeating: "x",count:131_072)); preconditionFailure("overflow") } catch {}
        let linked = files.appendingPathComponent("link.ipynb")
        try fm.createSymbolicLink(at:linked, withDestinationURL:file)
        do { _ = try ClaudeScienceNotebookMaterial(linked); preconditionFailure("linked notebook") } catch {}

        let window = NSWindow(contentRect: NSRect(x:40,y:50,width:710,height:680), styleMask:[.titled], backing:.buffered, defer:false)
        window.isReleasedWhenClosed = false
        let book = ClaudeScienceNotebook.shared
        let id = book.selected
        var opened = [URL]()
        window.contentView = NSHostingView(rootView: ScrollView { ClaudeScienceWorkspaceView(chooseNotebook:{ file }).padding(18) }
            .environment(\.openURL, OpenURLAction { url in opened.append(url); return .handled }))
        window.makeKeyAndOrderFront(nil)
        defer { book.drafts.removeValue(forKey: id); window.close() }
        func find(_ id: String) -> AnyObject? {
            var pending: [AnyObject] = [window], visited = Set<ObjectIdentifier>()
            while let item = pending.popLast() {
                guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
                if id == "disclosure", item.accessibilityRole?() == NSAccessibility.Role.disclosureTriangle,
                   item.accessibilityLabel?() == "旧版 Claude Science 与资料迁移" { return item }
                if item.accessibilityIdentifier?() == id { return item }
                pending += item.accessibilityChildren?() as? [NSObject] ?? []
            }
            return nil
        }
        func wait(_ reason: String, _ body: () -> Bool) throws {
            let end = Date(timeIntervalSinceNow: 8)
            repeat { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.03)); if body() { return } } while Date() < end
            throw Failure(step:reason)
        }
        try wait("official link + migration triangle") { find("science.official") != nil && find("disclosure") != nil }
        guard find("science.official")?.accessibilityPerformPress?() == true else { throw Failure(step:"press official Science link") }
        try wait("open official Science destination") { opened == [ClaudeScienceMigration.workspace] }
        guard find("disclosure")?.accessibilityPerformPress?() == true else { throw Failure(step:"open migration helper") }
        try wait("official migration preflight") { find("science.migration.desktop") != nil && find("science.migration.transfer") != nil }
        guard find("science.migration.transfer")?.accessibilityPerformPress?() == true else { throw Failure(step:"press official migration link") }
        try wait("open official migration destination") { opened == [ClaudeScienceMigration.workspace, ClaudeScienceMigration.transfer] }
        guard find("science.migration.notebook")?.accessibilityPerformPress?() == true else { throw Failure(step:"read exported notebook") }
        try wait("native source preview") { find("science.material.preview") != nil && find("science.material.insert") != nil }
        precondition(book.drafts[id, default: ""].isEmpty)
        guard find("science.material.insert")?.accessibilityPerformPress?() == true else { throw Failure(step:"stage cell") }
        try wait("only selected cell staged") { book.drafts[id]?.contains("measured results") == true && find("science.material.preview") == nil }
        precondition(!(book.drafts[id] ?? "").contains("secret"))
        print("PASS real migration disclosure → isolated notebook → source-only preview → selected cell staged without network or execution")
        print("PASS web and migration URLs, local installation and running state, absent and symlinked orgs, file and draft limits")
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
