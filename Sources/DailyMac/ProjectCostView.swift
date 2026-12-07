import SwiftUI

struct ProjectCostView: View {
    var ledger: UsageLedger = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var period = ProjectCostPeriod.month
    @State private var revision = 0
    @State private var report: ProjectCostReport?
    @State private var budgets: [String: ProjectBudget] = [:]
    @State private var failure: String?
    @State private var limit = 12
    @State private var expanded: String?
    @State private var editing: ProjectCostRow?
    @State private var rates = false

    private struct Request: Equatable { let period: ProjectCostPeriod; let revision: Int }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "chart.bar.xaxis.ascending").foregroundStyle(LumaTheme.mint)
                Text("项目 AI 成本").font(.system(size: 22, weight: .semibold, design: .rounded))
                Spacer()
                Picker("统计周期", selection: $period) {
                    ForEach(ProjectCostPeriod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).accessibilityLabel("刷新项目成本").accessibilityIdentifier("projectCosts.refresh")
            }
            if let failure { Text(failure).foregroundStyle(LumaTheme.warm) }
            if let report {
                HStack(spacing: 12) {
                    stat("账本金额", money(report.totals.recordedUSD), .mint)
                    stat("费率估算", money(report.totals.estimatedUSD), LumaTheme.lavender)
                    stat("未定价记录", String(report.totals.unknown), LumaTheme.warm)
                }
                HStack {
                    Text("\(report.since.formatted(.dateTime.month().day())) 至今 · \(report.totals.events) 条计量")
                    Spacer()
                    Button("模型费率") { rates = true }.buttonStyle(.link)
                }.font(.caption).foregroundStyle(.secondary)
                if report.rows.isEmpty {
                    ContentUnavailableView("还没有项目用量", systemImage: "folder",
                        description: Text("用 Codex、Claude Code 或 OpenCode 完成一次请求后刷新。"))
                }
                ForEach(report.rows.prefix(limit)) { project in row(project) }
                if report.rows.count > limit {
                    Button("显示更多项目（共 \(report.rows.count) 项）") { limit += 24 }.buttonStyle(.link)
                }
                Text("按 Git 工作树归集，其他目录按日志里的工作路径归集。估算展示标准 API 等价值，按当前参考单价或自定义费率回算。订阅实付金额和网关收据单独核算。")
                    .font(.caption).foregroundStyle(.secondary)
                let partial = report.coverage.filter { $0.limited || $0.unavailable || $0.unverifiedEvents > 0 }
                if !partial.isEmpty {
                    Text("样本覆盖不完整 · " + partial.map { entry in
                        let state = entry.unavailable ? "来源不可用" : (entry.limited ? "达到读取上限" : "部分计量无法核实")
                        return entry.source.title + "（" + state + "）"
                    }.joined(separator: "、")).font(.caption).foregroundStyle(LumaTheme.warm)
                }
                if report.lookupLimited { Text("超出目录解析上限的记录已列入未归属项目。").font(.caption) }
            } else if failure == nil {
                ProgressView("正在归集项目账本…").frame(maxWidth: .infinity, minHeight: 100)
            }
        }
        .padding(20)
        .background(LinearGradient(colors: [LumaTheme.mint.opacity(0.09), LumaTheme.panel, LumaTheme.lavender.opacity(0.09)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(LumaTheme.line))
        .task(id: Request(period: period, revision: revision), priority: .utility) {
            report = nil; failure = nil; limit = 12
            do {
                let saved = try ProjectBudgets.shared.snapshot()
                let value = try await ledger.projectCosts(period, rates: GatewayTariffBook.shared.snapshot(), budgets: saved)
                try Task.checkCancellation()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { budgets = saved; report = value }
            } catch is CancellationError {} catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
        .sheet(item: $editing) { row in
            ProjectBudgetEditor(project: row, existing: budgets[row.id]) { revision += 1 }
        }
        .sheet(isPresented: $rates, onDismiss: { revision += 1 }) {
            VStack(alignment: .leading, spacing: 14) {
                Text("项目估算费率").font(.title2.weight(.semibold))
                Text("按服务商和完整模型 ID 匹配。项目账本按当前费率重新估算缺少金额的记录；已记录金额始终优先。")
                    .font(.callout).foregroundStyle(.secondary)
                GatewayTariffView()
                Text("内置参考价核对日期为 2026-12-07。Claude 标准价仅在能确定输入、缓存和输出计量时使用。").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Link("Claude 标准 API 价格", destination: URL(string: "https://platform.claude.com/docs/en/about-claude/pricing")!)
                    Link("OpenAI 标准 API 价格", destination: URL(string: "https://developers.openai.com/api/docs/pricing")!)
                }
                HStack { Spacer(); Button("完成") { rates = false }.keyboardShortcut(.defaultAction) }
            }.padding(22).frame(width: 490)
        }
    }

    private func stat(_ title: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(tint)
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6).contentTransition(reduceMotion ? .identity : .numericText())
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
    }

    private func row(_ project: ProjectCostRow) -> some View {
        let open = expanded == project.id
        return VStack(alignment: .leading, spacing: 9) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded = open ? nil : project.id }
            } label: {
                HStack {
                    Image(systemName: "folder").foregroundStyle(LumaTheme.mint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project.name).font(.headline).lineLimit(1)
                        Text(project.path ?? "工作目录缺失或有冲突").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(money(project.range.observedUSD)).font(.headline.monospacedDigit())
                        Text("\(project.range.tokens.formatted(.number.notation(.compactName))) tokens").font(.caption).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0)).font(.caption)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint(open ? "折叠明细" : "展开客户端明细与预算")
            if let budget = budgets[project.id] {
                let amount = project.month.observedUSD
                let status = budget.status(total: amount)
                let label: String = switch status {
                case .unknown: "金额待确认"; case .under: "已计金额低于阈值"; case .approaching: "达到提醒阈值"; case .exceeded: "达到月预算"
                }
                ProgressView(value: min(1, (amount ?? 0) / budget.dollars))
                    .tint(status == .exceeded || status == .approaching ? LumaTheme.warm : LumaTheme.mint)
                Text("本月 \(money(amount)) / \(money(budget.dollars)) · \(label) · \(project.month.unknown) 条未定价")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if open {
                ForEach(UsageAnalyticsSource.allCases, id: \.self) { source in
                    if let part = project.sources[source] {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.title + " · " + (project.models[source] ?? []).sorted().prefix(6).joined(separator: "、"))
                                .lineLimit(2).font(.callout.weight(.medium))
                            Text("账本 \(money(part.recordedUSD))   估算 \(money(part.estimatedUSD))   未定价 \(part.unknown) 条")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                if project.path != nil { Button(budgets[project.id] == nil ? "设置月预算" : "编辑月预算") { editing = project }.buttonStyle(.link) }
            }
        }.padding(12).background(Color.primary.opacity(open ? 0.055 : 0.028), in: RoundedRectangle(cornerRadius: 12))
    }

    private func money(_ amount: Double?) -> String {
        amount.map { $0.formatted(.currency(code: "USD").precision(.fractionLength(2...6))) } ?? "—"
    }
}

private struct ProjectBudgetEditor: View {
    @Environment(\.dismiss) private var dismiss
    let project: ProjectCostRow
    let existing: ProjectBudget?
    let saved: () -> Void
    @State private var dollars: String
    @State private var warning: Double
    @State private var error: String?

    init(project: ProjectCostRow, existing: ProjectBudget?, saved: @escaping () -> Void) {
        self.project = project; self.existing = existing; self.saved = saved
        _dollars = State(initialValue: existing.map { String($0.dollars) } ?? "")
        _warning = State(initialValue: existing?.warningPercent ?? 80)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("项目月预算").font(.title2.weight(.semibold))
            Text(project.path ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            TextField("每个自然月的预算（USD）", text: $dollars).textFieldStyle(.roundedBorder)
            Text("达到 \(Int(warning))% 时在项目账本中提醒")
            Slider(value: $warning, in: 1...100, step: 1)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                if existing != nil { Button("移除预算", role: .destructive) { store(nil) } }
                Spacer(); Button("取消") { dismiss() }
                Button("保存") { store(.init(dollars: Double(dollars) ?? .nan, warningPercent: warning)) }
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 430)
    }

    private func store(_ budget: ProjectBudget?) {
        do {
            try ProjectBudgets.shared.set(budget, for: project.id)
            saved(); dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
