import Foundation

/// Korean labels for the original token fields (the original app was Chinese/English).
enum L10n {
    static func fieldName(_ field: DisplayField) -> String {
        switch field {
        case .total: return "누적 토큰"
        case .input: return "입력"
        case .output: return "출력"
        case .cacheHit: return "캐시 적중"
        case .cacheMiss: return "캐시 아님"
        case .context: return "컨텍스트"
        case .contextPercent: return "컨텍스트 %"
        case .reasoning: return "추론 출력"
        case .thread: return "작업 ID"
        default: return "?"
        }
    }

    static func fieldValue(_ field: DisplayField, _ value: String) -> String {
        let prefix: String
        switch field {
        case .total: prefix = "누적"
        case .input: prefix = "입력"
        case .output: prefix = "출력"
        case .cacheHit: prefix = "캐시"
        case .cacheMiss: prefix = "캐시 아님"
        case .context: prefix = "컨텍스트"
        case .reasoning: prefix = "추론"
        case .thread: prefix = "작업"
        default: prefix = ""
        }
        return prefix.isEmpty ? value : "\(prefix) \(value)"
    }
}
