import CoreGraphics
import Foundation

/// A session row's buttons in the Ctrl list, left to right (Windows TokenStripForm.SessionButton).
public enum SessionButton: Equatable, Sendable, CaseIterable {
    case compact, keep, ping

    public var title: String {
        switch self {
        case .compact: return "압축"
        case .keep: return "유지"
        case .ping: return "핑"
        }
    }

    /// A button that cannot be pressed is drawn in the divider colour and does nothing when clicked.
    public func enabled(_ row: ClaudeCacheSessionRow) -> Bool {
        switch self {
        case .compact: return row.canCompact
        case .keep: return row.canKeep
        case .ping: return row.canPing
        }
    }

    /// 유지 is filled while on, 압축 while it waits for its second press.
    public func filled(_ row: ClaudeCacheSessionRow) -> Bool {
        switch self {
        case .compact: return row.arming
        case .keep: return row.keeping
        case .ping: return false
        }
    }
}

/// The two fonts of a session row: the label font (state, the line saying there are none), the value font (name, time
/// left, the buttons' words).
public enum SessionFont: Sendable { case label, value }

/// The "Claude 캐시 세션" rows of the Ctrl list (Windows TokenStripForm.MeasureSessions, SessionListWidth,
/// SessionButtons, the session part of OnMouseUp): name, time left and size, the plugin's state, then 압축, 유지 and
/// 핑 at the right edge. Widths are measured by the caller (`measure`), so the same numbers drive drawing and clicks.
public enum SessionList {
    public struct Columns: Equatable, Sendable {
        public var name, left, state, compactButton, keepButton, button, gap: Double
        /// The row's width without the panel's padding.
        public var width: Double { name + left + state + compactButton + keepButton + button + 3 * gap + 2 * (gap / 2).rounded(.down) }
    }

    public static func columns(_ rows: [ClaudeCacheSessionRow], valueHeight: Double,
                               measure: (String, SessionFont) -> Double) -> Columns {
        // Each button is its word with a little room each side (user, 2026-11-12: "버튼 크기 줄여 좌우 여백을 줄여").
        let room = (valueHeight * 3 / 4).rounded(.down)
        return Columns(name: (rows.map { measure($0.name, .value) }.max() ?? 0) + 2,
                       left: (rows.map { measure($0.left, .value) }.max() ?? 0) + 2,
                       state: (rows.map { measure($0.state, .label) }.max() ?? 0) + 2,
                       compactButton: measure(SessionButton.compact.title, .value) + room,
                       keepButton: measure(SessionButton.keep.title, .value) + room,
                       button: measure(SessionButton.ping.title, .value) + room,
                       gap: max(8, (valueHeight * 4 / 5).rounded(.down)))
    }

    /// The width the session part of the list needs without the panel's padding: its rows, or the line saying there
    /// are none (SessionListWidth).
    public static func width(_ rows: [ClaudeCacheSessionRow], valueHeight: Double, measure: (String, SessionFont) -> Double) -> Double {
        rows.isEmpty ? measure(ClaudeCachePings.noneText, .label) + 4 : columns(rows, valueHeight: valueHeight, measure: measure).width
    }

    public struct Button: Equatable, Sendable {
        public var rect: CGRect
        public var id: String
        public var kind: SessionButton
        public var enabled: Bool
        public var filled: Bool
    }

    /// Where each row's 압축, 유지 and 핑 are, in the list's flipped coordinates (y down): drawn there and clicked there.
    /// - Parameters:
    ///   - right: the content's right edge (the panel's right edge less its padding).
    ///   - top: the first session row's top.
    public static func buttons(_ rows: [ClaudeCacheSessionRow], columns: Columns, right: Double, top: Double,
                               rowHeight: Double) -> [Button] {
        let inset = max(2, (rowHeight / 7).rounded(.down))
        let height = rowHeight - 2 * inset
        let half = (columns.gap / 2).rounded(.down)
        let keepRight = right - columns.button - half
        let compactRight = keepRight - columns.keepButton - half
        return rows.enumerated().flatMap { index, row -> [Button] in
            let y = top + Double(index) * rowHeight + inset
            return [
                (CGRect(x: compactRight - columns.compactButton, y: y, width: columns.compactButton, height: height), SessionButton.compact),
                (CGRect(x: keepRight - columns.keepButton, y: y, width: columns.keepButton, height: height), .keep),
                (CGRect(x: right - columns.button, y: y, width: columns.button, height: height), .ping),
            ].map { Button(rect: $0.0, id: row.id, kind: $0.1, enabled: $0.1.enabled(row), filled: $0.1.filled(row)) }
        }
    }
}

/// What a click on the open Ctrl list does (Windows TokenStripForm.OnMouseUp): a session's button, nothing (a greyed
/// button: no pin either), the week's login line, or anything else (the list's own click: pin or close).
public enum ListClick: Equatable, Sendable {
    case session(id: String, button: SessionButton)
    case nothing
    case login
    case other

    /// - Parameters:
    ///   - buttons: `SessionList.buttons` of the open list.
    ///   - loginLine: the login line's text box (`ListContent.loginRow`), nil without one.
    public static func at(_ point: CGPoint, buttons: [SessionList.Button], loginLine: CGRect?) -> ListClick {
        if let hit = buttons.first(where: { $0.rect.contains(point) }) {
            return hit.enabled ? .session(id: hit.id, button: hit.kind) : .nothing
        }
        if let loginLine, loginLine.contains(point) { return .login }
        return .other
    }
}
