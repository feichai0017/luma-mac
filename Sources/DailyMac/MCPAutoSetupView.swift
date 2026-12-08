import SwiftUI

struct MCPAutoSetupView: View {
    @State private var rows = [MCPAutoSetup.Row]()
    @State private var selected = Set<MCPAutoSetup.Client>()
    @State private var refreshID = 0
    @State private var busy = false
    @State private var feedback = [String]()
    @State private var removing: MCPAutoSetup.Row?
    private let setup = MCPAutoSetup()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("接入栖光 MCP 工具", systemImage: "wrench.and.screwdriver").font(.headline)
                Spacer()
                Button("重新检查") { refreshID += 1 }.disabled(busy)
                    .accessibilityIdentifier("agentSetup.mcp.refresh")
            }
            Text("选择客户端后，栖光会登记栖光的只读工具和维护提示。重新打开客户端后生效；如项目要求信任或批准，按客户端提示确认。")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(rows) { row in
                HStack {
                    Toggle(isOn: Binding(get: { selected.contains(row.client) }, set: { value in
                        if value { selected.insert(row.client) } else { selected.remove(row.client) }
                    })) { Text(row.client.title).font(.body.weight(.medium)) }
                        .toggleStyle(.checkbox).disabled(busy || row.state != .available)
                    Spacer()
                    Text(row.state.label).font(.caption).foregroundStyle(row.state == .registered ? .mint : .secondary)
                    if row.state == .registered {
                        Button("撤销") { removing = row }.buttonStyle(.borderless).disabled(busy)
                    }
                }.help(row.file)
                if !row.file.isEmpty, row.state != .absent {
                    Text(row.file).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            HStack {
                Button("接入所选客户端") {
                    apply(rows.filter { selected.contains($0.client) }, remove: false)
                }.disabled(busy || selected.isEmpty).accessibilityIdentifier("agentSetup.mcp.apply")
                if busy { ProgressView().controlSize(.small) }
            }
            ForEach(feedback, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
        }
        .task(id: refreshID) {
            busy = true
            let service = setup
            let next = await Task.detached(priority: .utility) { MCPAutoSetup.Client.allCases.map(service.inspect) }.value
            guard !Task.isCancelled else { return }
            rows = next
            selected.formIntersection(next.filter { $0.state == .available }.map(\.client))
            busy = false
        }
        .alert(item: $removing) { row in
            Alert(title: Text("撤销 " + row.client.title + " 的栖光工具登记？"),
                  message: Text(row.file),
                  primaryButton: .default(Text("撤销登记")) { apply([row], remove: true) },
                  secondaryButton: .cancel(Text("取消")))
        }
    }

    private func apply(_ targets: [MCPAutoSetup.Row], remove: Bool) {
        guard !busy, !targets.isEmpty else { return }
        busy = true; feedback = []
        let service = setup
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                targets.map { row -> String in
                    do {
                        let confirmed = try service.apply(row, remove: remove)
                        return confirmed.client.title + (remove ? " 已撤销。" : " 已登记。")
                    } catch {
                        return row.client.title + "：" + ((error as? CatalogFailure)?.message ?? "无法保存配置。")
                    }
                }
            }.value
            selected.removeAll(); feedback = result; refreshID += 1
        }
    }
}
