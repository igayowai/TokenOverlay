import Foundation
import CodexTokenCore

/// The menu's "Paseo 자동 압축" (Windows 설정 ▸ same name, settings PaseoCompactEnabled, default on) and its once-a-minute
/// scan (first 50 s after start, as Windows) on a queue of its own. Each try goes to
/// ~/Library/Application Support/TokenOverlay/paseo-compact.log (Windows' diagnostic log line).
final class PaseoAutoCompact {
    static let title = "Paseo 자동 압축"
    static let toolTip = "Paseo의 Codex·Antigravity·OpenCode 에이전트가 컨텍스트 \(AntigravityCompactor.at / 1000)K 이상에서 쉬고 "
        + "\(Int(AntigravityCompactor.quiet / 60))분 조용하면 캐시가 식기 전에 Paseo로 /compact를 보냄 "
        + "(\(Int(AntigravityCompactor.late / 60))분 넘게 쉰 에이전트, 하위 에이전트가 도는 에이전트는 안 함) · 도는 턴은 끊지 않음"
    static let firstAfter: TimeInterval = 50

    private let queue = DispatchQueue(label: "TokenOverlay.paseo-compact", qos: .utility)
    private let compactor = PaseoCompactor(logPath: (CodexCacheLog.defaultFolder as NSString).appendingPathComponent("paseo-compact.log"))
    private var timer: Timer?
    private var busy = false
    private var stopped = false

    /// settings.json PaseoCompactEnabled (default on), read and written by the app.
    var read: () -> Bool = { true }
    var write: (Bool) -> Void = { _ in }
    var enabled: Bool {
        get { read() }
        set { write(newValue); compactor.enabled = newValue }
    }

    func start() {
        compactor.enabled = enabled
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstAfter) { [weak self] in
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
            AppMemory.releaseUnusedMalloc()
            DispatchQueue.main.async { self?.busy = false }
        }
    }
}
