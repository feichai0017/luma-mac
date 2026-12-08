import SwiftUI

struct AgentRetentionSettingsView: View {
    let onChange: () -> Void
    private let settings = AgentRetentionSettings()
    @State private var retained = Set<String>()
    @State private var expanded = false
    @State private var feedback = ""

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text("开启后，该 Agent 的缓存仍会统计并按设置保留。保留 Codex 也会保护已归档会话。")
                    .font(.callout).foregroundStyle(LumaTheme.secondary)
                ForEach(AgentRetentionSettings.products, id: \.id) { product in
                    Toggle(product.name, isOn: Binding(
                        get: { retained.contains(product.id) },
                        set: { keep in
                            let saved = settings.setRetained(keep, product: product.id)
                            retained = settings.retainedProducts()
                            feedback = saved ? "" : "保留设置暂时无法写入。"
                            onChange()
                        }
                    )).toggleStyle(.switch).controlSize(.small)
                        .accessibilityLabel("保留 " + product.name + " 缓存")
                        .accessibilityIdentifier("maintenance.retain." + product.id)
                }
                if !feedback.isEmpty { Text(feedback).font(.caption).foregroundStyle(LumaTheme.warm) }
            }.padding(.top, 8)
        } label: {
            HStack {
                Label("缓存保留设置", systemImage: "lock.shield").font(.headline)
                Spacer()
                Text(retained.isEmpty ? "未设置" : "\(retained.count) 个 Agent").font(.caption).foregroundStyle(LumaTheme.secondary)
            }
        }.padding(12).lumaGlassSurface(tint: LumaTheme.mint, radius: 12)
        .onAppear { retained = settings.retainedProducts() }
        .onChange(of: expanded) { _, open in if open { retained = settings.retainedProducts() } }
    }
}
