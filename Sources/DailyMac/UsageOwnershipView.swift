import SwiftUI

/// Public account observations and explicit choices remain local to the Mac.
struct UsageOwnershipView: View {
    let source: UsageAnalyticsSource
    let profile: UUID
    let name: String
    let days: Int
    @Environment(\.dismiss) private var dismiss
    @State private var identities: [UsageObservedAccount] = []
    @State private var candidates: [UsageSessionCandidate] = []
    @State private var busy = false
    @State private var error: String?
    @State private var loading = true
    @State private var revision = 0
    @State private var selectedIdentity: UsageObservedAccount?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("用量归属").font(.title2.bold())
                Spacer()
                if busy || loading { ProgressView().controlSize(.small) }
                Button("刷新") { revision += 1 }.disabled(busy || loading)
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction).disabled(busy)
            }
            Text(source.title + "  ·  " + name + "  ·  近 \(days) 天").foregroundStyle(.secondary)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !identities.isEmpty {
                        Text("已观测的登录账号").font(.headline)
                        Text("关联后，该身份已有和后续可核对的计量都会归入本档案。").font(.callout).foregroundStyle(.secondary)
                        ForEach(identities) { row in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(row.identity.title)
                                    Text("最后观测 " + lumaTime(row.identity.observedAt)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if row.amounts.events > 0 { Text(row.amounts.total.formatted() + " Token").monospacedDigit() }
                                Button(row.identity.profileID == profile ? "解除关联" : "关联此档案") { selectedIdentity = row }
                                    .disabled(busy || loading || (row.identity.profileID == nil && identities.contains { $0.identity.profileID == profile }))
                            }.padding(10).lumaGlassSurface(tint: LumaTheme.mint, radius: 10)
                        }
                        Divider()
                    }
                    Text("按会话确认").font(.headline)
                    Text("每行只包含所选时段、该服务商下已经记录的用量。确认后仍可撤销，续聊产生的新用量单独核对。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !loading && candidates.isEmpty { Text("当前时段暂无可手动归属的模型计量。").foregroundStyle(.secondary) }
                    ForEach(candidates) { row in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.provider + " · " + row.model).lineLimit(2)
                                Text(row.sessionHint + "  ·  " + lumaTime(row.lastActivity)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text((row.partial ? "≥ " : "") + row.amounts.total.formatted() + " Token").monospacedDigit()
                            Button(row.profileID == profile ? "撤销归属" : "归入此档案") { assign(row) }
                                .disabled(busy || loading)
                        }.padding(10).lumaGlassSurface(tint: LumaTheme.lavender, radius: 10)
                    }
                }
            }
            if let error { Text(error).foregroundStyle(LumaTheme.warm).font(.callout) }
        }
        .padding(22).frame(width: 630, height: 510)
        .interactiveDismissDisabled(busy)
        .task(id: revision) { await refresh() }
        .alert(item: $selectedIdentity) { row in
            let linking = row.identity.profileID == nil
            return Alert(title: Text(linking ? "将这个登录账号关联到「\(name)」？" : "解除与「\(name)」的关联？"),
                         message: Text(row.identity.title),
                         primaryButton: .default(Text(linking ? "关联" : "解除关联")) { link(row) },
                         secondaryButton: .cancel(Text("取消")))
        }
    }

    private func refresh() async {
        loading = true
        do {
            let items = try await UsageLedger.shared.sessionCandidates(source: source, days: days)
            let observed = source == .antigravity
                ? try await UsageLedger.shared.observedAntigravity(days: days)
                : try await UsageLedger.shared.observedHarness(days: days)
            try Task.checkCancellation()
            identities = observed.filter { $0.identity.profileID == nil || $0.identity.profileID == profile }
            candidates = items.filter { $0.observedAccountID == nil && ($0.profileID == nil || $0.profileID == profile) }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func assign(_ row: UsageSessionCandidate) {
        change {
            try await UsageLedger.shared.assignSession(row.id, source: source, to: row.profileID == nil ? profile : nil,
                                                       expected: row.profileID, days: days)
        }
    }

    private func link(_ row: UsageObservedAccount) {
        change {
            let destination = row.identity.profileID == nil ? profile : nil
            if source == .antigravity {
                try await UsageLedger.shared.linkAntigravity(row.id, to: destination, expected: row.identity.profileID)
            } else {
                try await UsageLedger.shared.linkHarness(row.id, to: destination, expected: row.identity.profileID)
            }
        }
    }

    private func change(_ operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            do { try await operation() }
            catch { self.error = error.localizedDescription }
            busy = false
            revision += 1
        }
    }
}
