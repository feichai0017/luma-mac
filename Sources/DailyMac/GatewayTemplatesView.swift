import SwiftUI

struct GatewayTemplatesView: View {
    @ObservedObject var model: LocalGatewayModel
    @State private var editing: GatewayProviderTemplate?
    @State private var distributing: GatewayProviderTemplate?
    @State private var deleting: GatewayProviderTemplate?
    @State private var unlinking: BindingRow?
    @State private var issue = ""

    private struct BindingRow: Identifiable {
        let template: UUID
        let plan: GatewayPlan
        let track: GatewayTrack
        var id: String { plan.id.uuidString + track.rawValue }
    }
    private func rows(_ value: GatewayProviderTemplate) -> [BindingRow] {
        model.state.plans.flatMap { plan in
            GatewayTrack.allCases.compactMap { track in
                plan.links?[track]?.template == value.id ? BindingRow(template: value.id, plan: plan, track: track) : nil
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("共享上游模板", systemImage: "square.stack.3d.up").font(.headline)
                Spacer()
                Button("新建模板") {
                    if let first = model.state.identities.first {
                        editing = .init(name: "", identity: first.id, model: nil)
                    }
                }.disabled(model.state.identities.isEmpty)
            }
            Text(model.state.identities.isEmpty ? "先添加服务账号，即可为多个客户端复用其上游和默认模型。" : "编辑模板会同步已关联客户端的继承字段，每条路由可单独覆盖账号或模型。")
                .font(.callout).foregroundStyle(LumaTheme.secondary)
            ForEach(model.state.templates) { item in
                let bindings = rows(item)
                HStack {
                    VStack(alignment: .leading) {
                        Text(item.name).font(.body.weight(.semibold))
                        Text((model.state.identities.first { $0.id == item.identity }?.name ?? "账号已移除") + " · " + (item.model ?? "沿用客户端模型"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("关联客户端") { distributing = item }
                    Button("编辑") { editing = item }
                    Button { deleting = item } label: { Image(systemName: "trash") }.help("删除模板并保留当前路由")
                }
                if !bindings.isEmpty {
                    DisclosureGroup("已关联 \(bindings.count) 条路由") {
                        ForEach(bindings) { binding in
                            HStack {
                                Text(binding.plan.name + " · " + binding.track.label).font(.caption)
                                Spacer()
                                Button("解除关联") { unlinking = binding }.buttonStyle(.link)
                            }
                        }
                    }
                }
            }
            if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(LumaTheme.warm) }
        }
        .padding(13).background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 13))
        .sheet(item: $editing) { GatewayTemplateEditor(model: model, initial: $0) }
        .sheet(item: $distributing) { GatewayTemplateDistribution(model: model, template: $0) }
        .confirmationDialog("删除上游模板？", isPresented: Binding(get:{ deleting != nil }, set:{ if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button("删除模板", role: .destructive) { perform { try model.removeTemplate(item.id) } }
        } message: { item in
            let names = rows(item).map { $0.plan.name + " · " + $0.track.label }
            Text("「" + item.name + "」将被删除。已下发的账号和模型会保留。\n" + names.joined(separator: "\n"))
        }
        .confirmationDialog("解除模板关联？", isPresented: Binding(get:{ unlinking != nil }, set:{ if !$0 { unlinking = nil } }), presenting: unlinking) { row in
            Button("解除关联") { perform { try model.unlinkTemplate(row.template, plan: row.plan.id, track: row.track) } }
        } message: { row in Text("「" + row.plan.name + "」的 " + row.track.label + " 将保留当前账号和模型。之后可以独立编辑。") }
    }
    private func perform(_ action: () throws -> Void) {
        do { try action(); issue = "" } catch { issue = error.localizedDescription }
    }
}

private struct GatewayTemplateEditor: View {
    @ObservedObject var model: LocalGatewayModel
    @Environment(\.dismiss) private var dismiss
    @State private var value: GatewayProviderTemplate
    @State private var modelName: String
    @State private var issue = ""
    init(model: LocalGatewayModel, initial: GatewayProviderTemplate) {
        self.model = model
        _value = State(initialValue: initial); _modelName = State(initialValue: initial.model ?? "")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("上游模板").font(.title2.bold())
            TextField("模板名称", text: $value.name)
            Picker("默认账号", selection: $value.identity) {
                ForEach(model.state.identities) { Text($0.name + " · " + $0.provider.rawValue).tag($0.id) }
            }
            TextField("默认模型 ID，留空沿用客户端请求", text: $modelName)
            if let account = model.state.identities.first(where: { $0.id == value.identity }) {
                Text(account.origin + " · " + GatewayTrack.allCases.filter { account.supports($0) }.map(\.label).joined(separator: " / "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            GatewayTemplateLibraryEditor(items: Binding(get: { value.library ?? [] }, set: { value.library = $0 }))
            let linked = model.state.plans.flatMap { plan in GatewayTrack.allCases.compactMap { lane in
                plan.links?[lane]?.template == value.id ? plan.name + " / " + lane.label : nil
            } }
            if !linked.isEmpty {
                Text("继承字段会同步至 " + linked.joined(separator: "、")).font(.caption).foregroundStyle(.secondary)
            }
            if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(LumaTheme.warm) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction); Spacer()
                Button("保存模板") {
                    do {
                        let clean = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
                        value.model = clean.isEmpty ? nil : clean
                        try model.saveTemplate(value); dismiss()
                    } catch { issue = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(value.name.isEmpty)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 470)
    }
}

private struct GatewayTemplateDistribution: View {
    @ObservedObject var model: LocalGatewayModel
    let template: GatewayProviderTemplate
    @Environment(\.dismiss) private var dismiss
    @State private var planID: UUID
    @State private var chosen = Set<GatewayTrack>()
    @State private var links: [GatewayTrack:GatewayTemplateLink] = [:]
    @State private var issue = ""

    init(model: LocalGatewayModel, template: GatewayProviderTemplate) {
        self.model = model; self.template = template
        _planID = State(initialValue: template.id)
    }
    private var target: GatewayPlan? { model.state.plans.first { $0.id == planID } }
    private func link(_ track: GatewayTrack) -> GatewayTemplateLink { links[track] ?? GatewayTemplateLink(template: template.id) }
    private func compatible(_ track: GatewayTrack) -> Bool {
        let account = link(track).accountOverride ?? template.identity
        return model.state.identities.first(where: { $0.id == account })?.supports(track) == true
    }
    private func load() {
        links = target?.links?.filter { $0.value.template == template.id } ?? [:]
        chosen = Set(links.keys)
        issue = ""
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("关联客户端").font(.title2.bold())
            Picker("目标方案", selection: $planID) {
                if !model.state.plans.contains(where: { $0.id == template.id }) { Text("新建方案 · " + template.name).tag(template.id) }
                ForEach(model.state.plans) { Text($0.name).tag($0.id) }
            }.onChange(of: planID) { _, _ in load() }
            ForEach(GatewayTrack.allCases) { track in
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(track.label, isOn: Binding(get:{ chosen.contains(track) }, set:{ if $0 { chosen.insert(track) } else { chosen.remove(track) } }))
                        .toggleStyle(.checkbox).font(.headline)
                    if chosen.contains(track) {
                        Picker("账号", selection: Binding(get:{ link(track).accountOverride }, set:{ id in
                            var edited = link(track); edited.accountOverride = id; links[track] = edited
                        })) {
                            Text("继承模板账号").tag(nil as UUID?)
                            ForEach(model.state.identities.filter { $0.supports(track) }) { item in
                                Text("覆盖 · " + item.name).tag(Optional(item.id))
                            }
                        }
                        TextField("覆盖模型，留空继承 " + (template.model ?? "客户端请求"), text: Binding(get:{ link(track).modelOverride ?? "" }, set:{ text in
                            var edited = link(track); edited.modelOverride = text.isEmpty ? nil : text; links[track] = edited
                        }))
                        if let library = template.library, !library.isEmpty {
                            Menu("从模型库选择") {
                                ForEach(library) { item in Button(item.id) { var choice = link(track); choice.modelOverride = item.id; links[track] = choice } }
                            }
                            Toggle("使用模板中该模型的费率", isOn: Binding(get: { link(track).useTemplateRates ?? (link(track).accountOverride == nil || link(track).accountOverride == template.identity) },
                                set: { value in var choice = link(track); choice.useTemplateRates = value; links[track] = choice })).font(.caption)
                        }
                        if !compatible(track) { Text("此账号没有该协议的原生接口。请选择兼容账号，或在跨协议代理中配置 LiteLLM。").font(.caption).foregroundStyle(LumaTheme.warm) }
                        if let current = target?.routes[track], let account = model.state.identities.first(where: { $0.id == current.identity }) {
                            Text("当前路由：" + account.name + " · " + (current.model ?? "客户端请求")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.padding(9).frame(maxWidth: .infinity, alignment: .leading).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            }
            Text("只更新勾选的路由。已接入该方案的客户端在下一次请求使用新设置。").font(.caption).foregroundStyle(.secondary)
            if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(LumaTheme.warm) }
            HStack { Button("取消") { dismiss() }.keyboardShortcut(.cancelAction); Spacer()
                Button("应用到所选路由") {
                    do {
                        let bindings = Dictionary(uniqueKeysWithValues: chosen.map { ($0, link($0)) })
                        try model.distribute(template.id, to: planID, links: bindings); dismiss()
                    } catch { issue = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(chosen.isEmpty || chosen.contains(where: { !compatible($0) }))
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 495).onAppear { load() }
    }
}

private struct GatewayTemplateLibraryEditor: View {
    @Binding var items: [GatewayTemplateModel]
    @State private var editing = false
    @State private var existing = ""
    @State private var name = ""
    @State private var withRate = false
    @State private var input = ""
    @State private var cached = ""
    @State private var output = ""
    @State private var write = ""
    @State private var issue = ""

    var body: some View {
        DisclosureGroup("模型库与费率 · \(items.count)") {
            VStack(alignment: .leading, spacing: 5) {
                ScrollView {
                    ForEach(items) { item in
                        HStack {
                            Text(item.id).lineLimit(1)
                            Spacer()
                            Button("编辑") { edit(item) }.buttonStyle(.link)
                            Button("移除") { items.removeAll { $0.id == item.id } }.buttonStyle(.link)
                        }
                    }
                }.frame(maxHeight: 100)
                Button("添加模型") { edit(nil) }
            }
        }.sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 10) {
                Text("模板模型").font(.title3.bold())
                TextField("服务商模型 ID", text: $name).disabled(!existing.isEmpty)
                Toggle("设置 USD / 百万 token 费率", isOn: $withRate)
                if withRate {
                    Grid(alignment: .leading) {
                        GridRow { Text("未缓存输入"); TextField("例如 1.25", text: $input) }
                        GridRow { Text("缓存读取"); TextField("例如 0.125", text: $cached) }
                        GridRow { Text("输出"); TextField("例如 10.0", text: $output) }
                        GridRow { Text("缓存写入"); TextField("选填", text: $write) }
                    }
                }
                if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(LumaTheme.warm) }
                HStack { Button("取消") { editing = false }; Spacer(); Button("保存模型") { save() }.keyboardShortcut(.defaultAction) }
            }.textFieldStyle(.roundedBorder).padding(20).frame(width: 380)
        }
    }
    private func edit(_ item: GatewayTemplateModel?) {
        existing = item?.id ?? ""; name = existing; withRate = item?.rate != nil
        input = item?.rate.map { String($0.input) } ?? ""; cached = item?.rate.map { String($0.cached) } ?? ""
        output = item?.rate.map { String($0.output) } ?? ""; write = item?.rate?.cacheWrite.map { String($0) } ?? ""
        issue = ""; editing = true
    }
    private func save() {
        do {
            let id = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, id.utf8.count <= 160, id.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.:/-]*$"#, options: .regularExpression) != nil,
                  existing == id || !items.contains(where: { $0.id == id }) else { throw GatewayPoolError("请填写唯一的有效模型 ID。") }
            var rate: GatewayTariff?
            if withRate {
                guard let i = Double(input), let c = Double(cached), let o = Double(output), write.isEmpty || Double(write) != nil
                else { throw GatewayPoolError("请填写数值费率。") }
                rate = try GatewayTariff(provider: nil, model: id, input: i, cached: c, output: o, cacheWrite: Double(write)).validated()
            }
            items.removeAll { $0.id == id }
            items.append(.init(id: id, rate: rate))
            items.sort { $0.id < $1.id }
            editing = false
        } catch { issue = error.localizedDescription }
    }
}
