import SwiftUI
import AppKit

struct StorageView: View {
    @ObservedObject var engine: MacEngine
    @Binding var selected: Set<String>
    @Binding var scope: StorageScope
    let showPlan: () -> Void
    @State private var expanded: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var selectedBytes: Int64 { engine.items.filter { selected.contains($0.id) }.reduce(0) { $0+$1.bytes } }

    var body: some View {
        let visibleItems = engine.items.filter(scope.includes)
        VStack(alignment:.leading,spacing:18) {
            HStack(alignment:.center,spacing:12) {
                VStack(alignment:.leading,spacing:5) {
                    Text(scope == .all ? "缓存检查" : "\(scope.title) · 占用明细").font(.system(size:20,weight:.semibold))
                    Text(engine.lastScan.map { "上次完成 \(lumaTime($0))" } ?? "检查应用与开发工具的已知缓存位置。")
                        .font(.system(size:13)).foregroundStyle(LumaTheme.secondary)
                }
                Spacer()
                if engine.isScanning {
                    Button("取消扫描"){engine.cancelScan()}.buttonStyle(LumaButton())
                } else {
                    Button { engine.startScan() } label: {
                        Label(engine.lastScan == nil ? "开始扫描" : "重新扫描",systemImage:"viewfinder")
                    }.buttonStyle(LumaButton(primary:true))
                }
            }.padding(.top,4)
            if engine.isScanning {
                VStack(alignment:.leading,spacing:11) {
                    HStack { Text(engine.phase).font(.subheadline); Spacer(); Text(engine.progress,format:.percent.precision(.fractionLength(0))).font(.subheadline.monospacedDigit()) }
                    ProgressView(value:min(1,max(0,engine.progress))).progressViewStyle(.linear)
                }.padding(16).background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:13))
            }

            if engine.lastScan == nil && !engine.isScanning {
                VStack(spacing:15) {
                    ZStack {
                        Circle().fill(LumaTheme.lavender.opacity(0.07)).frame(width:85,height:85)
                        Circle().strokeBorder(LumaTheme.lavender.opacity(0.24),lineWidth:0.8).frame(width:69,height:69)
                        Image(systemName:"internaldrive").font(.system(size:28,weight:.light)).foregroundStyle(LumaTheme.lavender)
                    }
                    Text(engine.phase == "扫描已取消" ? "扫描已取消" : "尚无扫描结果").font(.system(size:20,weight:.semibold))
                    Text("开始扫描后，逐项查看路径、占用和数据来源。").foregroundStyle(LumaTheme.secondary).font(.subheadline)
                }.frame(maxWidth:.infinity,minHeight:290)
                    .background(LumaTheme.panel.opacity(0.55),in:RoundedRectangle(cornerRadius:17))
            } else if engine.lastScan != nil || !engine.items.isEmpty {
                if !engine.items.isEmpty {
                    StorageMixPanel(items: engine.items, scope: scope, select: changeScope)
                }
                HStack {
                    Text(engine.isScanning && engine.lastScan != nil ? "上次检查的缓存位置" : "缓存位置").font(.system(size:15,weight:.semibold))
                    Text("\(visibleItems.count)").font(.caption.monospacedDigit()).foregroundStyle(LumaTheme.secondary)
                    Spacer()
                    Text("\(visibleItems.contains(where: \.partial) ? "至少 " : "已识别 ")\(lumaBytes(visibleItems.reduce(0) { $0+$1.bytes }))")
                        .font(.system(size:12,weight:.medium)).foregroundStyle(LumaTheme.secondary)
                    Menu {
                        Button("全部位置"){ changeScope(.all) }
                        Button("所有 Agent 产物"){ changeScope(.agents) }
                        Button("开发工具"){ changeScope(.developer) }
                        ForEach(Array(Set(engine.items.compactMap(\.agentProduct))).sorted(),id:\.self) { product in
                            Button(product){ changeScope(.product(product)) }
                        }
                    } label:{ Label(scope.title,systemImage:"line.3.horizontal.decrease.circle") }
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("筛选缓存位置")
                }
                if visibleItems.isEmpty {
                    Text(scope == .all ? "在本次可读取的范围内，没有发现已知缓存。" : "在此次扫描范围内，没有发现这个分类的缓存。").font(.subheadline).foregroundStyle(LumaTheme.secondary)
                } else {
                    VStack(spacing:0) {
                        ForEach(visibleItems, id:\.id) { item in
                            VStack(alignment:.leading,spacing:0) {
                                HStack(spacing:12) {
                                    Toggle(isOn: Binding(get:{selected.contains(item.id)},set:{ value in
                                        if value { selected.insert(item.id) } else { selected.remove(item.id) }
                                    })) { Text("选择 \(item.title)") }
                                        .labelsHidden().toggleStyle(.checkbox)
                                        .disabled(item.partial || item.bytes == 0 || engine.isScanning)
                                        .accessibilityLabel("选择 \(item.title)")
                                    Button {
                                        withAnimation(reduceMotion ? nil : .easeInOut(duration:0.18)) {
                                            expanded = expanded == item.id ? nil : item.id
                                        }
                                    } label: {
                                        HStack(spacing:10) {
                                            Image(systemName:"folder").font(.system(size:16)).foregroundStyle(LumaTheme.lavender)
                                            VStack(alignment:.leading,spacing:3) {
                                                Text(item.title).font(.system(size:13,weight:.semibold)).lineLimit(2).fixedSize(horizontal:false,vertical:true)
                                                if let product = item.agentProduct {
                                                    Text([product,item.artifactKind].compactMap{$0}.joined(separator:" · "))
                                                        .font(.system(size:10,weight:.medium)).foregroundStyle(LumaTheme.lavender)
                                                }
                                            }
                                            Spacer()
                                            if item.partial { Text("部分统计").font(.caption).foregroundStyle(LumaTheme.warm) }
                                            Text(lumaBytes(item.bytes)).font(.system(size:13,weight:.medium,design:.rounded)).monospacedDigit()
                                            Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold)).foregroundStyle(LumaTheme.secondary)
                                                .rotationEffect(.degrees(expanded==item.id ? 90 : 0))
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                        .accessibilityIdentifier("storage.inspect." + item.id)
                                }.padding(.horizontal,15).padding(.vertical,14)
                                if expanded == item.id {
                                    VStack(alignment:.leading,spacing:8) {
                                        Text(item.detail).font(.system(size:12)).foregroundStyle(LumaTheme.secondary).fixedSize(horizontal:false,vertical:true)
                                        HStack(alignment:.top,spacing:8) {
                                            Text(item.path).font(.system(size:11,design:.monospaced)).lineLimit(3)
                                                .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                                            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:item.path)]) } label:{
                                                Label("在 Finder 中显示",systemImage:"arrow.up.right.square").font(.system(size:11))
                                            }.buttonStyle(.plain).foregroundStyle(LumaTheme.lavender)
                                        }
                                    }.padding(.leading,46).padding(.trailing,16).padding(.bottom,13)
                                        .transition(reduceMotion ? .identity : .opacity)
                                }
                            }
                            if item.id != visibleItems.last?.id { Divider().overlay(LumaTheme.line) }
                        }
                    }.background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:14))
                    HStack {
                        VStack(alignment:.leading,spacing:4) {
                            Text("已选 \(selected.count) 项 · \(lumaBytes(selectedBytes))").font(.system(size:13,weight:.semibold)).monospacedDigit()
                            Text("预览中可将支持的缓存移到废纸篓").font(.caption).foregroundStyle(LumaTheme.secondary)
                        }
                        Spacer()
                        Button(action: showPlan) {
                            Label("预览所选项目",systemImage:"list.bullet.rectangle")
                        }.buttonStyle(LumaButton(primary:true)).disabled(selected.isEmpty || engine.isScanning)
                    }
                }
            }
        }
    }
    private func changeScope(_ next: StorageScope) {
        guard scope != next else { return }
        selected.removeAll()
        expanded = nil
        scope = next
    }
}

private struct StorageMixPanel: View {
    let items: [CacheItem]
    let scope: StorageScope
    let select: (StorageScope) -> Void

    private struct Group {
        let scope: StorageScope
        let tint: Color
        let bytes: Int64
        let partial: Bool
        var amount: String { (partial ? "至少 " : "") + lumaBytes(bytes) }
    }

    private func group(_ kind: StorageScope, color: Color) -> Group {
        let entries = items.filter(kind.includes)
        return Group(scope: kind, tint: color, bytes: entries.reduce(0) { $0 + $1.bytes }, partial: entries.contains(where: \.partial))
    }

    var body: some View {
        let agent = group(.agents, color: LumaTheme.mint)
        let developer = group(.developer, color: LumaTheme.lavender)
        let groups = [agent, developer]
        let total = agent.bytes + developer.bytes
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("缓存占用构成").font(.headline)
                Spacer()
                Text((agent.partial || developer.partial ? "至少 " : "") + lumaBytes(total))
                    .font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    ForEach(groups, id: \.scope.title) { part in
                        if total > 0, part.bytes > 0 {
                            Button { toggle(part.scope) } label: {
                                LinearGradient(colors: [part.tint.opacity(0.72), part.tint],
                                               startPoint: .leading, endPoint: .trailing)
                                    .frame(width: geometry.size.width * CGFloat(part.bytes) / CGFloat(total))
                            }
                            .buttonStyle(.plain)
                            .help(part.scope.title + " · " + part.amount)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(.white.opacity(0.08))
                .clipShape(Capsule())
            }
            .frame(height: 12).accessibilityHidden(true)
            HStack(spacing: 8) {
                ForEach(groups, id: \.scope.title) { part in
                    Button { toggle(part.scope) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: scope == part.scope ? "checkmark.circle.fill" : "circle.fill")
                                .font(.system(size: scope == part.scope ? 11 : 7)).foregroundStyle(part.tint)
                            Text(part.scope.title)
                            Text(part.amount).monospacedDigit().foregroundStyle(LumaTheme.secondary)
                        }
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(part.tint.opacity(scope == part.scope ? 0.15 : 0.045), in: Capsule())
                    }
                    .buttonStyle(WorkspaceRowStyle())
                    .accessibilityLabel(part.scope.title + "，" + part.amount)
                    .accessibilityAddTraits(scope == part.scope ? .isSelected : [])
                    .accessibilityIdentifier(part.scope == .agents ? "storage.mix.agents" : "storage.mix.developer")
                    .help(scope == part.scope ? "显示全部位置" : "只看" + part.scope.title)
                }
            }
        }
        .padding(16)
        .background(shape.fill(LinearGradient(colors: [LumaTheme.panel, LumaTheme.mint.opacity(0.087)],
                                              startPoint: .leading, endPoint: .trailing)))
        .overlay(shape.strokeBorder(LumaTheme.line, lineWidth: 0.8))
    }

    private func toggle(_ part: StorageScope) { select(scope == part ? .all : part) }
}

struct AgentUsageView: View {
    @ObservedObject var engine: MacEngine
    let showStorage: (StorageScope) -> Void
    @State private var expanded: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private func countText(_ n: Int64?) -> String {
        guard let n else { return "—" }
        return n.formatted(.number.grouping(.automatic).locale(Locale(identifier:"en_US")))
    }
    private func symbol(_ text: String) -> String {
        let id=text.lowercased()
        if id.contains("codex") { return "terminal" }
        if id.contains("claude") { return "asterisk" }
        if id.contains("harness") { return "point.3.connected.trianglepath.dotted" }
        if id.contains("opencode") { return "chevron.left.forwardslash.chevron.right" }
        return "triangle"
    }
    private func accent(_ text: String) -> Color {
        let id=text.lowercased()
        if id.contains("claude") { return LumaTheme.warm }
        if id.contains("codex") { return LumaTheme.mint }
        return LumaTheme.lavender
    }
    var body: some View {
        VStack(alignment:.leading,spacing:19) {
            HStack(alignment:.center,spacing:12) {
                VStack(alignment:.leading,spacing:5) {
                    Text("本机会话统计").font(.system(size:20,weight:.semibold))
                    Text("按 Agent 查看 token 与计量来源。").font(.subheadline).foregroundStyle(LumaTheme.secondary)
                }
                Spacer()
                if engine.isLoadingUsage {
                    HStack(spacing:7) { ProgressView().controlSize(.small); Text("正在读取").font(.subheadline) }.foregroundStyle(LumaTheme.secondary)
                } else {
                    Button { engine.loadUsage() } label:{ Label("刷新用量",systemImage:"arrow.clockwise") }.buttonStyle(LumaButton())
                }
            }.padding(.top,4)
            Button { showStorage(.agents) } label:{
                HStack(spacing:11) {
                    Image(systemName:"externaldrive").font(.system(size:19)).foregroundStyle(LumaTheme.lavender)
                    VStack(alignment:.leading,spacing:4) {
                        Text("Agent 磁盘产物").font(.system(size:14,weight:.semibold))
                        if engine.lastScan == nil {
                            Text("前往空间清理扫描后，可查看本机占用。").font(.caption).foregroundStyle(LumaTheme.secondary)
                        } else {
                            let products=engine.items.filter(StorageScope.agents.includes)
                            Text("\(products.count) 个位置 · \(products.contains(where: \.partial) ? "至少 " : "")\(lumaBytes(products.reduce(0){$0+$1.bytes}))")
                                .font(.caption).foregroundStyle(LumaTheme.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName:"chevron.right").font(.caption).foregroundStyle(LumaTheme.secondary)
                }
                .padding(14).background(LumaTheme.lavender.opacity(0.065),in:RoundedRectangle(cornerRadius:12))
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            if engine.agents.isEmpty && !engine.isLoadingUsage {
                Label("尚未发现可读取的本地 Agent 记录。",systemImage:"tray").font(.subheadline).foregroundStyle(LumaTheme.secondary)
            }
            VStack(spacing:12) {
                ForEach(engine.agents,id:\.id) { agent in
                    VStack(alignment:.leading,spacing:13) {
                        HStack(spacing:12) {
                            Image(systemName:symbol(agent.id + agent.title)).font(.system(size:16,weight:.medium)).foregroundStyle(accent(agent.id + agent.title))
                                .frame(width:32,height:32).background(accent(agent.id + agent.title).opacity(0.12),in:RoundedRectangle(cornerRadius:9))
                            Text(agent.title).font(.system(size:16,weight:.semibold))
                            Text(agent.installed ? "已检测到" : agent.hasLocalData ? "历史记录" : "未检测到").font(.caption).foregroundStyle(LumaTheme.secondary)
                            Spacer()
                            Button {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration:0.18)) { expanded = expanded==agent.id ? nil : agent.id }
                            } label:{
                                HStack(spacing:5) { Text("数据来源"); Image(systemName:expanded==agent.id ? "chevron.up" : "chevron.down").font(.system(size:9)) }
                                    .font(.system(size:11,weight:.medium)).foregroundStyle(LumaTheme.lavender)
                            }.buttonStyle(.plain)
                        }
                        if agent.installed || agent.hasLocalData || agent.inputTokens != nil || agent.outputTokens != nil {
                            if let caption = agent.usageCaption {
                                Text(caption).font(.caption).foregroundStyle(LumaTheme.secondary)
                            } else if agent.sampledEvents > 0 {
                                Text("近 7 天已读样本 · \(agent.sampledEvents) 条事件").font(.caption).foregroundStyle(LumaTheme.secondary)
                            } else if agent.inputTokens != nil || agent.outputTokens != nil {
                                Text("最近一次调用").font(.caption).foregroundStyle(LumaTheme.secondary)
                            }
                            HStack(spacing:24) {
                                metric("输入 token",agent.inputTokens)
                                metric("输出 token",agent.outputTokens)
                                metric("缓存 token",agent.cachedTokens)
                            }
                        }
                        if expanded==agent.id {
                            Divider()
                            if let observed = agent.observedAt { Text("最近样本 · \(lumaTime(observed))").font(.caption).foregroundStyle(LumaTheme.secondary) }
                            Text(agent.detail).font(.system(size:12)).foregroundStyle(LumaTheme.secondary).fixedSize(horizontal:false,vertical:true)
                                .frame(maxWidth:.infinity,alignment:.leading)
                            Button { showStorage(.product(agent.title)) } label: {
                                Label("查看此 Agent 的磁盘产物",systemImage:"folder")
                                    .font(.system(size:12,weight:.medium)).foregroundStyle(LumaTheme.lavender)
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal,17).padding(.vertical,14)
                        .background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:14))
                }
            }
            Label("缺少计量记录的字段显示为「—」。",systemImage:"info.circle")
                .font(.caption).foregroundStyle(LumaTheme.secondary)
        }
    }
    private func metric(_ name:String,_ value:Int64?) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(name).font(.system(size:11)).foregroundStyle(LumaTheme.secondary)
            Text(countText(value)).font(.system(size:18,weight:.medium,design:.rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
