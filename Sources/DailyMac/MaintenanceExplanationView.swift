import AppKit
import SwiftUI

struct MaintenanceExplanationView: View {
    let facts: [MaintenanceExplanation.Fact]
    @State private var system = MaintenanceExplanation.SystemStatus.unavailable
    @State private var tags: [OllamaLocalTag] = []
    @State private var selected = ""
    @State private var explanation: String?
    @State private var provider = ""
    @State private var status = ""
    @State private var busy = false
    @State private var job: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(MaintenanceExplanation.rules(facts)).font(.callout).textSelection(.enabled)
            if !facts.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) { controls }
                    VStack(alignment: .leading, spacing: 6) { controls }
                }
                if !tags.isEmpty {
                    HStack {
                        Picker("本机 Ollama", selection: $selected) {
                            ForEach(tags) { Text(verbatim: $0.name).tag($0.name) }
                        }.frame(maxWidth: 250).disabled(busy)
                        Button("生成解读") {
                            if let tag = tags.first(where: { $0.name == selected }) {
                                generate(using: tag.name) { snapshot in
                                    try await MaintenanceExplanation.generate(facts: snapshot, model: tag, client: LocalOllamaClient(numericLoopback: true))
                                }
                            }
                        }.disabled(busy || selected.isEmpty)
                    }
                }
                if system != .available { Text(system.message).font(.caption).foregroundStyle(.secondary) }
            }
            if let explanation {
                VStack(alignment: .leading, spacing: 5) {
                    Label(provider, systemImage: "cpu").font(.caption.weight(.semibold)).foregroundStyle(LumaTheme.mint)
                    Text(verbatim: explanation).textSelection(.enabled).font(.callout)
                }.padding(11).frame(maxWidth: .infinity, alignment: .leading).lumaGlassSurface(tint: LumaTheme.mint, radius: 10)
            }
            if !status.isEmpty { Text(verbatim: status).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityIdentifier("maintenance.explanation")
        .onAppear { system = MaintenanceExplanation.systemStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            system = MaintenanceExplanation.systemStatus()
        }
        .onDisappear { reset() }
        .onChange(of: facts) { _, _ in reset() }
        .onChange(of: selected) { _, _ in explanation = nil }
    }

    @ViewBuilder private var controls: some View {
        if system == .available {
            Button("用 Apple Intelligence 解读") {
                generate(using: "Apple Intelligence") { try await MaintenanceExplanation.generateWithSystem(facts: $0) }
            }.disabled(busy).accessibilityIdentifier("explanation.apple")
        }
        Button(tags.isEmpty ? "查找本机 Ollama 模型" : "刷新 Ollama 模型") { discover() }
            .disabled(busy).accessibilityIdentifier("explanation.ollama")
        if busy {
            ProgressView().controlSize(.small)
            Button("取消") { reset() }.buttonStyle(.borderless)
        }
    }

    @MainActor private func reset() {
        job?.cancel()
        job = nil
        busy = false
        explanation = nil
        status = ""
    }

    @MainActor private func discover() {
        reset()
        busy = true
        job = Task {
            do {
                let models = try await LocalOllamaClient(numericLoopback: true).tags()
                try Task.checkCancellation()
                tags = models
                if !models.contains(where: { $0.name == selected }) { selected = models.first?.name ?? "" }
                status = models.isEmpty ? "Ollama 中没有可选的本地模型。" : ""
            } catch {
                guard !Task.isCancelled else { return }
                tags = []
                selected = ""
                status = "暂时无法读取本机 Ollama 的模型列表。"
            }
            busy = false
        }
    }

    @MainActor private func generate(using source: String, run: @escaping ([MaintenanceExplanation.Fact]) async throws -> String) {
        guard !busy else { return }
        reset()
        busy = true
        let reviewed = facts
        job = Task {
            do {
                let text = try await run(reviewed)
                try Task.checkCancellation()
                explanation = text
                provider = source
            } catch {
                guard !Task.isCancelled else { return }
                system = MaintenanceExplanation.systemStatus()
                status = (error as? OllamaSetupError)?.message ?? "本机模型暂时无法生成解读。"
            }
            busy = false
        }
    }
}
