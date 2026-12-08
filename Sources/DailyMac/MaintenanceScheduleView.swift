import SwiftUI

struct MaintenanceScheduleSettingsView: View {
    @ObservedObject private var schedule = MaintenanceSchedule.shared
    @State private var expanded = false
    @State private var thresholdMiB = ""
    private var thresholdValue: Int64? {
        guard let value = Int64(thresholdMiB), value >= 0, value <= Int64.max / 1_048_576 else { return nil }
        return value * 1_048_576
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("每天在后台检查", isOn: Binding(get: { schedule.options.enabled },
                    set: { enabled in schedule.configure { $0.enabled = enabled } })).toggleStyle(.switch)
                if schedule.options.enabled {
                    HStack {
                        Picker("检查时段", selection: Binding(get: { schedule.options.hour },
                            set: { hour in schedule.configure { $0.hour = hour } })) {
                            ForEach(0..<24, id: \.self) { hour in
                                Text(String(format: "%02d:00–%02d:59", hour, hour)).tag(hour)
                            }
                        }.fixedSize()
                        Spacer()
                    }
                    Text("在本机清醒且栖光菜单栏运行时检查。错过当天时段会等到下一天。").font(.caption).foregroundStyle(LumaTheme.secondary)
                    Toggle("检查全部 Agent", isOn: Binding(get: { schedule.options.allProducts },
                        set: { all in schedule.configure { $0.allProducts = all } })).toggleStyle(.checkbox)
                    if !schedule.options.allProducts {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading) {
                            ForEach(AgentProductRule.all, id: \.id) { product in
                                Toggle(product.name, isOn: Binding(get: { schedule.options.productIDs.contains(product.id) },
                                    set: { add in
                                        schedule.configure {
                                            if add { $0.productIDs.insert(product.id) } else { $0.productIDs.remove(product.id) }
                                        }
                                    })).toggleStyle(.checkbox)
                            }
                        }
                        if schedule.options.scope.isEmpty { Text("选择至少一个 Agent 才会检查。").font(.caption) }
                    }
                    HStack {
                        Text("菜单提醒阈值")
                        TextField("MiB", text: $thresholdMiB).textFieldStyle(.roundedBorder).frame(width: 90)
                            .accessibilityLabel("菜单提醒阈值，MiB")
                            .onSubmit { saveThreshold() }
                        Text("MiB").foregroundStyle(LumaTheme.secondary)
                        Button("保存") { saveThreshold() }
                            .disabled(thresholdValue == nil || thresholdValue == schedule.options.minimumBytes)
                    }
                    if thresholdValue == nil { Text("请输入非负整数 MiB。").font(.caption) }
                }
                if schedule.busy { ProgressView("正在复查").controlSize(.small) }
                if let value = schedule.latest {
                    Text("上次后台复查 · " + lumaTime(value.observedAt)).font(.callout.weight(.medium))
                    Text("可复核 \(value.candidateCount) 项 · \(lumaBytes(value.candidateBytes))。检查 \(value.scope.count) 个 Agent，\(value.productsWithData) 个有产物，\(value.partialItems) 项统计不完整，\(value.uncertainItems) 项状态待核对。")
                        .font(.caption).foregroundStyle(LumaTheme.secondary)
                } else if schedule.options.enabled { Text("等待首次后台复查。").font(.caption).foregroundStyle(LumaTheme.secondary) }
                if let issue = schedule.issue { Text(issue).font(.caption).foregroundStyle(LumaTheme.warm) }
            }.padding(.top, 8)
        } label: {
            HStack {
                Label("后台维护复查", systemImage: "clock.badge.checkmark").font(.headline)
                Spacer()
                Text(schedule.options.enabled ? String(format: "每天 %02d 时", schedule.options.hour) : "已关闭")
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
            }
        }.padding(12).lumaGlassSurface(tint: LumaTheme.mint, radius: 12)
        .onAppear { thresholdMiB = String(schedule.options.minimumBytes / 1_048_576) }
    }

    private func saveThreshold() {
        if let value = thresholdValue { schedule.configure { $0.minimumBytes = value } }
    }
}

struct MaintenanceScheduleNotice: View {
    @ObservedObject private var schedule = MaintenanceSchedule.shared
    let openReview: () -> Void

    var body: some View {
        if schedule.shouldPrompt, let latest = schedule.latest {
            Button(action: openReview) {
                HStack {
                    Label("后台维护复查", systemImage: "clock.badge.checkmark")
                    Spacer()
                    Text(lumaBytes(latest.candidateBytes) + " 可复核").monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption2)
                }.font(.caption.weight(.medium)).padding(8)
            }.buttonStyle(WorkspaceRowStyle())
                .help("查看 \(latest.candidateCount) 项缓存并重新核对")
                .accessibilityIdentifier("menu.scheduledReview")
        }
    }
}
