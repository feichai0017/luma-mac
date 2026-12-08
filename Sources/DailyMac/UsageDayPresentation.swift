import Foundation

extension UsageDailySource {
    func dayLabel(isPartial: Bool) -> String {
        switch state {
        case .metered:
            guard let tokens else { return "有计量" }
            let number = tokens.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(Locale(identifier: "zh_CN")))
            return (activityOnlyEvents > 0 || isPartial ? "≥ " : "") + number + " Token"
        case .activityOnly: return "有活动 · 未计量"
        case .noRecords: return "未见记录"
        case .unknown: return "数据不足"
        }
    }
}
