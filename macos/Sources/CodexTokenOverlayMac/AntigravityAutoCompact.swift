import Foundation
import CodexTokenCore

/// The menu's "Antigravity 자동 압축" (Windows 설정 ▸ same name, settings AntigravityCompactEnabled, default on) and its
/// once-a-minute scan (first 40 s after start) on a queue of its own. Each try goes to
/// ~/Library/Application Support/TokenOverlay/antigravity-compact.log (Windows' diagnostic log line).
final class AntigravityAutoCompact {
    static let title = "Antigravity 자동 압축"
    static let toolTip = "컨텍스트 \(AntigravityCompactor.at / 1000)K 이상 대화가 답을 마치고 \(Int(AntigravityCompactor.quiet / 60))분 조용하면 "
        + "캐시가 식기 전에 Antigravity의 /compact로 압축 (\(Int(AntigravityCompactor.late / 60))분 넘게 쉰 대화는 안 함) · 창은 건드리지 않음 · "
        + "압축된 대화는 캡슐에 '압축됨'"

    private let queue = DispatchQueue(label: "TokenOverlay.antigravity-compact", qos: .utility)
    private let compactor = AntigravityCompactor(
        transport: .localServer, logPath: (CodexCacheLog.defaultFolder as NSString).appendingPathComponent("antigravity-compact.log"))
    private var timer: Timer?
    private var busy = false
    private var stopped = false

    /// settings.json AntigravityCompactEnabled (default on), read and written by the app.
    var read: () -> Bool = { true }
    var write: (Bool) -> Void = { _ in }
    var enabled: Bool {
        get { read() }
        set { write(newValue); compactor.enabled = newValue }
    }

    func start() {
        compactor.enabled = enabled
        DispatchQueue.main.asyncAfter(deadline: .now() + AntigravityCompactor.firstAfter) { [weak self] in
            guard let self, !self.stopped, self.timer == nil else { return }
            self.scan()
            self.timer = Timer.scheduledTimer(withTimeInterval: AntigravityCompactor.every, repeats: true) { [weak self] _ in self?.scan() }
        }
    }

    func stop() {
        stopped = true
        timer?.invalidate()
        timer = nil
    }

    private func scan() {
        guard !stopped, enabled, !busy else { return }
        busy = true
        queue.async { [weak self, compactor] in
            autoreleasepool {
                _ = compactor.scan()
            }
            DispatchQueue.main.async { self?.busy = false }
        }
    }
}
