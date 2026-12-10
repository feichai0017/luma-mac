import SwiftUI

struct AccountAdviceView: View {
    let advice: AccountAdvice
    let current: UUID?
    let choose: (AccountProfile) -> Void
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("按可用额度选择", systemImage: "chart.bar.xaxis").font(.headline)
                Spacer()
                Button(expanded ? "收起比较" : "查看比较") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
                }.buttonStyle(.link).accessibilityIdentifier("accounts.advice.details")
            }
            switch advice.outcome {
            case .preferred(let id):
                if let row = advice.rows.first(where: { $0.id == id }), case .measured(let reading) = row.state {
                    Text("「" + row.profile.name + "」最紧张的窗口仍余 " + percent(reading.remaining) + "，在可比较的档案中最高。")
                        .font(.callout)
                    if current == id {
                        Label("已是启动器默认账号", systemImage: "checkmark.circle").foregroundStyle(LumaTheme.mint)
                    } else {
                        Button("启动器下次使用「" + row.profile.name + "」") { choose(row.profile) }
                            .buttonStyle(LumaButton(primary: true)).accessibilityIdentifier("accounts.advice.choose")
                    }
                }
            case .insufficient: Text("需要至少两份在最近 15 分钟取得、仍有效的同客户端配额记录。")
            case .differentWindows: Text("这些档案返回的窗口范围不同，无法比较整体剩余额度。")
            case .exhausted: Text("每份可比较的档案都至少有一个窗口已用满。")
            case .tied: Text("多份档案并列最高，当前默认选择可继续使用。")
            }
            if expanded {
                Divider()
                ForEach(advice.rows) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.profile.name).font(.subheadline.weight(.medium))
                        Text(detail(row)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("每份档案取已报告窗口中最低的剩余比例。仅比较窗口范围相同的有效记录。选择通过栖光启动器在下次启动生效，运行中的会话继续使用原登录。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .lumaGlassSurface(tint: LumaTheme.mint, radius: 12)
        .accessibilityIdentifier("accounts.advice")
    }

    private func percent(_ value: Decimal) -> String { value.formatted(.number.precision(.fractionLength(0...2))) + "%" }

    private func detail(_ row: AccountAdvice.Row) -> String {
        switch row.state {
        case .measured(let reading):
            let title = reading.limitingWindow.hasSuffix("已用") ? String(reading.limitingWindow.dropLast(2)) : reading.limitingWindow
            let time = reading.resetsAt.formatted(date: .abbreviated, time: .shortened)
            return title + " · 剩余 " + percent(reading.remaining) + " · " + time + " 重置"
        case .refreshFailed: return "正在刷新或上次读取失败"
        case .missing: return "缺少完整窗口或重置时间，请刷新记录"
        case .resetElapsed: return "窗口已到重置时间，请获取新记录"
        case .outdated: return "观测时间不在最近 15 分钟内"
        case .restricted: return "官方报告账号已触限，请等待新的服务端额度记录"
        case .unverifiedIdentity: return "这份额度缺少账号身份，请从此档案重新启动并接收配额"
        }
    }
}
