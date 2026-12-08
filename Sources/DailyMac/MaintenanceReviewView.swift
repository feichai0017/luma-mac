import SwiftUI

struct MaintenanceReviewView: View {
    var handoff: MaintenanceReviewLink? = nil
    var loadSnapshot: @MainActor (String?) async throws -> MaintenanceReview.Snapshot = { try await MaintenanceSchedule.shared.foregroundReview(product: $0) }
    var scanner = AgentArtifactScanner()
    var journal: AgentCleanupJournal = .standard
    @State private var snapshot: MaintenanceReview.Snapshot?
    @State private var selection = Set<String>()
    @State private var expandedProducts = Set<String>()
    @State private var showKept = false
    @State private var showLocations = false
    @State private var showExplanation = false
    @State private var showSettings = false
    @State private var acceptedRevision: String?
    @State private var approval: ReviewSelection?
    @State private var receiptRevision: String?
    @State private var receipts: [AgentArtifactReceipt] = []
    @State private var busy = false
    @State private var error = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct ReviewSelection: Identifiable {
        let id = UUID()
        let items: [AgentArtifact]
        let revision: String
    }

    private func needsAcknowledgement(_ revision: String) -> Bool {
        guard let handoff else { return false }
        return handoff.revision != revision && acceptedRevision != revision
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("缓存复核", systemImage: "sparkle.magnifyingglass").font(.title2.bold())
                Spacer()
                AgentCleanupHistoryButton(journal: journal) { refresh() }.disabled(busy)
                Button { refresh() } label: { Label("重新检查", systemImage: "arrow.clockwise") }
                    .buttonStyle(LumaButton()).disabled(busy).accessibilityIdentifier("review.refresh")
            }
            if busy { ProgressView("正在核对本机状态…").controlSize(.small) }
            if !error.isEmpty { Text(error).foregroundStyle(.secondary) }
            if let snapshot {
                summary(snapshot.report)
                if let handoff {
                    let stale = needsAcknowledgement(snapshot.report.candidateRevision)
                    HStack {
                        Label(stale ? "候选已变化，请核对本次结果" : "已核对 Agent 的扫描范围", systemImage: stale ? "arrow.triangle.2.circlepath" : "checkmark.circle")
                        if let id = handoff.product {
                            Text(AgentProductRule.all.first { $0.id == id }?.name ?? id)
                        }
                        Spacer()
                        if stale {
                            Button("使用本次结果") { acceptedRevision = snapshot.report.candidateRevision }
                                .disabled(busy).accessibilityIdentifier("review.acceptCurrent")
                        }
                    }.font(.callout).accessibilityElement(children: .contain).accessibilityIdentifier("review.handoff")
                }
                if !receipts.isEmpty {
                    ForEach(receipts) { row in
                        Label(row.message + " · " + String(row.id.split(separator: "|").last ?? ""),
                              systemImage: row.moved ? "checkmark.circle" : "info.circle").font(.caption)
                    }
                    if let receiptRevision, receipts.contains(where: \.moved) {
                        Button("复制回执编号") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(receiptRevision, forType: .string)
                        }.buttonStyle(LumaButton()).help("让 Agent 查询这次移动及放回的结果")
                            .accessibilityIdentifier("review.copyReceipt")
                    }
                }
                let actionable = snapshot.report.products.filter { $0.reviewableCount > 0 }
                let kept = snapshot.report.products.filter { $0.reviewableCount == 0 }
                ForEach(actionable) { product in productRow(product, snapshot) }
                if !selection.isEmpty {
                    let items = snapshot.candidates.filter { selection.contains($0.id) }
                    Button("核对所选 \(items.count) 项 · \(lumaBytes(items.reduce(0) { $0 + $1.allocatedBytes }))") {
                        approval = ReviewSelection(items: items, revision: snapshot.report.candidateRevision)
                    }.buttonStyle(LumaButton(primary: true)).disabled(busy || needsAcknowledgement(snapshot.report.candidateRevision))
                        .accessibilityIdentifier("review.confirmSelection")
                }
                if !kept.isEmpty {
                    DisclosureGroup("查看保留原因 · \(kept.count) 个 Agent", isExpanded: $showKept) {
                        ForEach(kept) { product in productRow(product, snapshot) }
                    }.accessibilityIdentifier("review.kept")
                }
                Button { showLocations = true } label: { Label("查看数据位置", systemImage: "folder") }
                    .buttonStyle(LumaButton()).accessibilityIdentifier("review.locations")
                if !snapshot.report.products.isEmpty {
                    DisclosureGroup("解读这次检查", isExpanded: $showExplanation) {
                        if showExplanation {
                            MaintenanceExplanationView(facts: snapshot.report.products.compactMap { product in
                                let protected = product.reasons.filter { $0.state == .protected || $0.state == .excluded }
                                return MaintenanceExplanation.Fact(product: product.id, selectableBytes: product.reviewableBytes,
                                    protectedCount: protected.reduce(0) { $0 + $1.count }, partialCount: product.partialCount)
                            }).id(snapshot.report.observedAt)
                        }
                    }
                }
            }
            DisclosureGroup("规则与定时复查", isExpanded: $showSettings) {
                if showSettings {
                    VStack(alignment: .leading, spacing: 8) {
                        AgentRetentionSettingsView(onChange: refresh).disabled(busy)
                        MaintenanceRuleSettingsView(onChange: refresh).disabled(busy)
                        MaintenanceScheduleSettingsView()
                    }.padding(.top, 6)
                }
            }.accessibilityIdentifier("review.settings")
        }
        .task { if snapshot == nil { refresh() } }
        .sheet(isPresented: $showLocations) {
            ScrollView { AgentArtifactsView(initialRows: snapshot?.artifacts ?? [], initialProduct: handoff?.product) }
                .frame(minWidth: 600, minHeight: 400)
        }
        .sheet(item: $approval) { plan in
            VStack(alignment: .leading, spacing: 15) {
                Text("移入废纸篓前核对").font(.title2.bold())
                Text("移动后可从清理记录放回。清空废纸篓才会释放相应空间。")
                ScrollView { VStack(alignment: .leading) { ForEach(plan.items) { row in
                    Text("~/" + row.relativePath + " · " + lumaBytes(row.allocatedBytes)).font(.caption.monospaced())
                } } }.frame(maxHeight: 180)
                HStack {
                    Spacer()
                    Button("取消") { approval = nil }.keyboardShortcut(.cancelAction).accessibilityIdentifier("review.cancel")
                    Button("移入废纸篓") { approval = nil; move(plan) }
                        .buttonStyle(LumaButton(primary: true)).accessibilityIdentifier("review.move")
                }
            }.padding(22).frame(minWidth: 450)
        }
    }

    private func summary(_ report: MaintenanceReview.Report) -> some View {
        let incomplete = report.products.reduce(0) { $0 + $1.partialCount }
        let title = report.reviewableCount > 0 ? lumaBytes(report.reviewableBytes) + " 可复核" :
            (incomplete > 0 ? "已核对部分暂无可清理缓存" : "暂无可清理缓存")
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 29, weight: .semibold, design: .rounded))
            Text("\(report.products.count) 个 Agent 有本机数据 · \(report.reviewableCount) 项可复核 · \(report.observedAt.formatted(date: .omitted, time: .shortened)) 检查")
                .font(.callout).foregroundStyle(LumaTheme.secondary)
            ReviewCoverageBar(products: report.products)
            if incomplete > 0 { Text("\(incomplete) 处仅统计了可读部分。").font(.caption).foregroundStyle(LumaTheme.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .lumaGlassSurface(tint: LumaTheme.mint, radius: 17)
            .accessibilityElement(children: .combine).accessibilityIdentifier("review.summary")
    }

    private func productRow(_ product: MaintenanceReview.Product, _ snapshot: MaintenanceReview.Snapshot) -> some View {
        let expanded = expandedProducts.contains(product.id)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    if expanded { expandedProducts.remove(product.id) } else { expandedProducts.insert(product.id) }
                }
            } label: {
                HStack {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption)
                    Text(product.name).font(.headline)
                    Spacer()
                    Text(product.reviewableCount > 0 ? lumaBytes(product.reviewableBytes) : "\(product.keptCount) 项保留")
                        .font(.callout.monospacedDigit()).foregroundStyle(LumaTheme.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("review.product." + product.id)
            if expanded {
                ForEach(product.reasons.filter { $0.state != .selectable }) { reason in
                    Text("\(reason.state.label) · \(reason.count) 项 · \(reason.state == .incomplete ? "至少 " : "")\(lumaBytes(reason.measuredBytes))")
                        .font(.caption).foregroundStyle(LumaTheme.secondary)
                }
                ForEach(snapshot.candidates.filter { $0.product == product.id }) { row in
                    Toggle(isOn: Binding(get: { selection.contains(row.id) }, set: { on in
                        if on { selection.insert(row.id) } else { selection.remove(row.id) }
                    })) {
                        Text("~/" + row.relativePath + " · " + lumaBytes(row.allocatedBytes)).font(.caption.monospaced())
                    }.toggleStyle(.checkbox).disabled(busy || needsAcknowledgement(snapshot.report.candidateRevision))
                        .accessibilityIdentifier("review.select." + row.id)
                }
            }
        }.padding(12).lumaGlassSurface(tint: LumaTheme.mint, radius: 12)
    }

    private func refresh() {
        guard !busy else { return }
        selection.removeAll()
        busy = true
        error = ""
        Task { @MainActor in
            defer { busy = false }
            do { snapshot = try await loadSnapshot(handoff?.product) }
            catch { snapshot = nil; self.error = "本次检查未完成，请重新检查。" }
        }
    }

    private func move(_ plan: ReviewSelection) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            let reader = scanner
            let receiptJournal = journal.tagged(plan.revision)
            receipts = await Task.detached(priority: .userInitiated) { reader.recycle(plan.items, journal: receiptJournal) }.value
            receiptRevision = plan.revision
            busy = false
            refresh()
        }
    }
}


private struct ReviewCoverageBar: View {
    let products: [MaintenanceReview.Product]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let reasons = products.flatMap(\.reasons)
        let candidates = reasons.filter { $0.state == .selectable }.reduce(Int64(0)) { $0 + $1.measuredBytes }
        let retained = reasons.filter { $0.state != .selectable && $0.state != .incomplete }.reduce(Int64(0)) { $0 + $1.measuredBytes }
        let partial = reasons.filter { $0.state == .incomplete }.reduce(Int64(0)) { $0 + $1.measuredBytes }
        let total = candidates + retained + partial
        if total > 0 {
            VStack(alignment: .leading, spacing: 7) {
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        Rectangle().fill(LumaTheme.mint)
                            .frame(width: geometry.size.width * CGFloat(candidates) / CGFloat(total))
                        Rectangle().fill(LumaTheme.lavender)
                            .frame(width: geometry.size.width * CGFloat(retained) / CGFloat(total))
                        Rectangle().fill(LumaTheme.warm)
                    }.clipShape(Capsule())
                }.frame(height: 5).accessibilityHidden(true)
                HStack(spacing: 14) {
                    legend("可复核", bytes: candidates, color: LumaTheme.mint)
                    legend("保留", bytes: retained, color: LumaTheme.lavender)
                    if partial > 0 { legend("部分统计 ≥", bytes: partial, color: LumaTheme.warm) }
                }.font(.caption.monospacedDigit())
            }.padding(.vertical, 5)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: total)
        }
    }

    private func legend(_ label: String, bytes: Int64, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(label + " " + lumaBytes(bytes))
        }
    }
}
