import SwiftUI

struct MaintenanceReviewView: View {
    @State private var snapshot: MaintenanceReview.Snapshot?
    @State private var selection = Set<String>()
    @State private var approval: ReviewSelection?
    @State private var receipts: [AgentArtifactReceipt] = []
    @State private var busy = false
    @State private var error = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct ReviewSelection: Identifiable {
        let id = UUID()
        let items: [AgentArtifact]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("维护建议", systemImage: "sparkle.magnifyingglass").font(.title2.bold())
                Spacer()
                AgentCleanupHistoryButton { refresh() }.disabled(busy)
                Button { refresh() } label: { Label("重新检查", systemImage: "arrow.clockwise") }
                    .buttonStyle(LumaButton()).disabled(busy).accessibilityIdentifier("review.refresh")
            }
            if busy { ProgressView().controlSize(.small) }
            if !error.isEmpty { Text(error).foregroundStyle(.secondary) }
            if let snapshot {
                let report = snapshot.report
                VStack(alignment: .leading, spacing: 7) {
                    Text(lumaBytes(report.reviewableBytes)).font(.system(size: 36, weight: .semibold, design: .rounded))
                        .monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText())
                    Text(report.reviewableCount == 0 ? "这次检查没有可移入废纸篓的缓存。" : "可复核的缓存 · \(report.reviewableCount) 项")
                    ReviewCoverageBar(products: report.products)
                    Text("仅统计本机能读取的已知目录。已检查于 \(report.observedAt.formatted(date: .omitted, time: .standard))。移入废纸篓后仍占用磁盘；清空前可在清理记录放回。")
                        .font(.caption).foregroundStyle(LumaTheme.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                    .lumaGlassSurface(tint: LumaTheme.mint, radius: 17)
                    .accessibilityElement(children: .combine).accessibilityIdentifier("review.summary")
                if !report.products.isEmpty {
                    ForEach(report.products) { product in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 9) {
                                ForEach(product.reasons) { reason in
                                    Text("\(reason.state.label) · \(reason.count) 项 · \(reason.state == .incomplete ? "至少 " : "")\(lumaBytes(reason.measuredBytes))")
                                        .font(.callout).foregroundStyle(LumaTheme.secondary)
                                }
                                ForEach(snapshot.candidates.filter { $0.product == product.id }) { row in
                                    Toggle(isOn: Binding(get: { selection.contains(row.id) }, set: { on in
                                        if on { selection.insert(row.id) } else { selection.remove(row.id) }
                                    })) {
                                        Text("~/" + row.relativePath).font(.caption.monospaced())
                                    }.toggleStyle(.checkbox).disabled(busy)
                                }
                            }.padding(.vertical, 7)
                        } label: {
                            HStack {
                                Text(product.name).font(.headline)
                                Spacer()
                                Text(product.reviewableCount > 0 ? lumaBytes(product.reviewableBytes) + " 可复核" : "\(product.keptCount) 项保留")
                                    .font(.callout.monospacedDigit()).foregroundStyle(LumaTheme.secondary)
                            }
                        }.padding(12).lumaGlassSurface(tint: LumaTheme.mint, radius: 12)
                    }
                    if !selection.isEmpty {
                        Button("核对所选 \(selection.count) 项") {
                            approval = ReviewSelection(items: snapshot.candidates.filter { selection.contains($0.id) })
                        }.buttonStyle(LumaButton(primary: true)).disabled(busy)
                    }
                    MaintenanceExplanationView(facts: report.products.compactMap {
                        MaintenanceExplanation.Fact(product: $0.id, selectableBytes: $0.reviewableBytes,
                                                    protectedCount: $0.reasons.filter { $0.state == .protected || $0.state == .excluded }.reduce(0) { $0 + $1.count }, partialCount: $0.partialCount)
                    }).id(report.observedAt)
                }
            }
            AgentRetentionSettingsView(onChange: refresh).disabled(busy)
            MaintenanceScheduleSettingsView()
            ForEach(receipts) { receipt in
                Label(receipt.message + " · " + String(receipt.id.split(separator: "|").last ?? ""),
                      systemImage: receipt.moved ? "checkmark.circle" : "info.circle").font(.callout)
            }
        }.task { if snapshot == nil { refresh() } }
        .sheet(item: $approval) { plan in
            VStack(alignment: .leading, spacing: 15) {
                Text("核对缓存").font(.title2.bold())
                Text("这些缓存可由应用重新生成。移动前会再次检查文件身份和应用的运行状态。")
                ScrollView { VStack(alignment: .leading) { ForEach(plan.items) { row in
                    Text("~/" + row.relativePath + " · " + lumaBytes(row.allocatedBytes)).font(.caption.monospaced())
                } } }.frame(maxHeight: 180)
                HStack {
                    Spacer()
                    Button("取消") { approval = nil }.keyboardShortcut(.cancelAction)
                    Button("移入废纸篓") { approval = nil; move(plan.items) }.buttonStyle(LumaButton(primary: true))
                }
            }.padding(22).frame(minWidth: 450)
        }
    }

    private func refresh() {
        guard !busy else { return }
        selection.removeAll()
        busy = true
        error = ""
        Task { @MainActor in
            defer { busy = false }
            do { snapshot = try await MaintenanceSchedule.shared.foregroundReview() }
            catch { snapshot = nil; self.error = "本次检查未完成，请重新检查。" }
        }
    }

    private func move(_ items: [AgentArtifact]) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            receipts = await Task.detached(priority: .userInitiated) { AgentArtifactScanner().recycle(items) }.value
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
