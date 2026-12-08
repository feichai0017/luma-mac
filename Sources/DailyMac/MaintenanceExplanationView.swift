import SwiftUI

struct MaintenanceExplanationView: View {
    let facts: [MaintenanceExplanation.Fact]
    @State private var tags: [OllamaLocalTag] = []
    @State private var selected = ""
    @State private var explanation: String?
    @State private var status = ""
    @State private var busy = false
    @State private var job: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("维护解读", systemImage: "text.magnifyingglass").font(.headline)
            Text(MaintenanceExplanation.rules(facts)).font(.callout).textSelection(.enabled)
            if !facts.isEmpty {
                HStack {
                    Button(tags.isEmpty ? "查找本机模型" : "刷新模型") { discover() }.disabled(busy)
                    if !tags.isEmpty {
                        Picker("本机 Ollama", selection: $selected) {
                            Text("选择模型").tag("")
                            ForEach(tags) { Text(verbatim: $0.name).tag($0.name) }
                        }.frame(maxWidth: 250).disabled(busy)
                        Button("生成解读") { generate() }.disabled(busy || selected.isEmpty)
                    }
                    if busy { ProgressView().controlSize(.small) }
                }
                Text("选择本机 Ollama 模型后，可用产品名、可审阅字节数、受保护项数和未完整扫描项数生成文字解读。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let explanation {
                VStack(alignment: .leading, spacing: 5) {
                    Label("本机模型解读", systemImage: "cpu").font(.caption.weight(.semibold)).foregroundStyle(LumaTheme.mint)
                    Text(verbatim: explanation).textSelection(.enabled).font(.callout)
                }.padding(11).frame(maxWidth: .infinity, alignment: .leading).lumaGlassSurface(tint: LumaTheme.mint, radius: 10)
            }
            if !status.isEmpty { Text(verbatim: status).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityIdentifier("maintenance.explanation")
        .onDisappear { reset() }
        .onChange(of: facts) { _, _ in reset() }
        .onChange(of: selected) { _, _ in explanation = nil }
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
                if !models.contains(where: { $0.name == selected }) { selected = "" }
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

    @MainActor private func generate() {
        guard !busy, let tag = tags.first(where: { $0.name == selected }) else { return }
        reset()
        busy = true
        let reviewed = facts
        job = Task {
            do {
                let text = try await MaintenanceExplanation.generate(facts: reviewed, model: tag, client: LocalOllamaClient(numericLoopback: true))
                try Task.checkCancellation()
                explanation = text
            } catch {
                guard !Task.isCancelled else { return }
                status = (error as? OllamaSetupError)?.message ?? "本机模型暂时无法生成解读，可继续查看上方的维护摘要。"
            }
            busy = false
        }
    }
}
