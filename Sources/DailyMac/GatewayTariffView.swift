import SwiftUI

struct GatewayTariffView: View {
    @State private var rows = GatewayTariffBook.shared.snapshot()
    @State private var edit: GatewayTariff?
    @State private var adding = false
    private func reload() { rows = GatewayTariffBook.shared.snapshot() }
    var body: some View {
        DisclosureGroup("自定义模型费率") {
            VStack(alignment:.leading,spacing:8) {
                ForEach(rows) { row in
                    HStack {
                        Text(row.provider?.rawValue ?? "CPA").foregroundStyle(.secondary)
                        Text(row.model).lineLimit(1)
                        Spacer()
                        Button("编辑") { edit = row }
                    }
                }
                Button("添加费率") { adding = true }
            }.padding(.vertical,5).font(.callout)
        }
        .onAppear { reload() }
        .sheet(isPresented:$adding,onDismiss:reload) { GatewayTariffEditor(existing:nil) }
        .sheet(item:$edit,onDismiss:reload) { row in GatewayTariffEditor(existing:row) }
    }
}

private struct GatewayTariffEditor: View {
    @Environment(\.dismiss) private var dismiss
    let existing: GatewayTariff?
    @State private var provider: LocalGatewayProvider?
    @State private var model = ""
    @State private var input = ""
    @State private var cached = ""
    @State private var output = ""
    @State private var write = ""
    @State private var issue = ""
    init(existing: GatewayTariff?) {
        self.existing = existing
        _provider = State(initialValue:existing == nil ? .openAI : existing?.provider)
        if let r = existing {
            _model = State(initialValue:r.model); _input = State(initialValue:String(r.input))
            _cached = State(initialValue:String(r.cached)); _output = State(initialValue:String(r.output))
            _write = State(initialValue:r.cacheWrite.map { String($0) } ?? "")
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("模型费率").font(.title2.bold())
            Text("单位为美元 / 百万 token。按上游返回的完整模型 ID 匹配，新费率应用于后续请求。").font(.callout).foregroundStyle(.secondary)
            Grid(alignment:.leading,horizontalSpacing:15,verticalSpacing:8) {
                GridRow { Text("服务"); Picker("服务",selection:$provider) {
                    ForEach(LocalGatewayProvider.allCases.filter { $0 != .custom }) { p in Text(p.rawValue).tag(Optional(p)) }
                    Text("托管 CPA").tag(nil as LocalGatewayProvider?)
                }.labelsHidden().disabled(existing != nil) }
                GridRow { Text("模型 ID"); TextField("例如 gpt-4.1-2025-04-14",text:$model).disabled(existing != nil) }
                GridRow { Text("未缓存输入"); TextField("0.00",text:$input) }
                GridRow { Text("缓存读取"); TextField("0.00",text:$cached) }
                GridRow { Text("输出"); TextField("0.00",text:$output) }
                GridRow { Text("缓存写入"); TextField("选填",text:$write) }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red).font(.caption) }
            HStack {
                if let existing { Button("移除费率",role:.destructive) {
                    do { try GatewayTariffBook.shared.remove(existing); dismiss() } catch { issue = error.localizedDescription }
                } }
                Spacer(); Button("取消") { dismiss() }
                Button("保存") { save() }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width:480)
    }
    private func save() {
        guard let i = Double(input), let c = Double(cached), let o = Double(output), write.isEmpty || Double(write) != nil else {
            issue = "请填写有效的单价。"; return
        }
        do {
            let rate = GatewayTariff(provider:provider,model:model.trimmingCharacters(in:.whitespacesAndNewlines),input:i,cached:c,output:o,cacheWrite:Double(write))
            if existing == nil && GatewayTariffBook.shared.snapshot().contains(where:{ $0.id == rate.id }) {
                throw GatewayPoolError("此模型的费率已存在，请选择编辑。")
            }
            try GatewayTariffBook.shared.save(rate); dismiss()
        } catch { issue = error.localizedDescription }
    }
}
