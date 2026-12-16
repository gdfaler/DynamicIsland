import Foundation
import Combine

struct CodexStatus: Equatable {
    var count: Int
    var needsPermission: Bool
}

/// A turn may outlive another chat's turn. Only its own Stop/Interrupt can remove it.
/// If a client quits without sending either, expire the stale entry with a one-shot timer.
final class CodexMonitor: ObservableObject {
    @Published private(set) var status: CodexStatus?
    var onFinish: (() -> Void)?
    var onPermission: (() -> Void)?

    // PermissionRequest precedes both automatic review and a human prompt.
    // Only users who review manually should see it as a request for attention.
    var showPermissionRequests = false {
        didSet {
            guard oldValue && !showPermissionRequests else { return }
            for key in turns.keys { turns[key]?.waiting = false }
            publish()
        }
    }

    private struct Turn {
        var waiting: Bool
        var expires: Date
    }
    private var turns: [String: Turn] = [:]
    // Stop can be the first event after a restart. Remember recent terminal events
    // separately so duplicates and late tool events cannot reopen a finished turn.
    private var ended: [String] = []
    private var expiry: Timer?
    private var observer: NSObjectProtocol?
    private let center = DistributedNotificationCenter.default()

    func setEnabled(_ enabled: Bool) {
        if enabled, observer == nil {
            observer = center.addObserver(forName: CodexEvent.notification, object: nil, queue: .main) {
                [weak self] note in
                guard let self, self.observer != nil, let message = note.object as? String,
                      let event = CodexEvent.decode(message) else { return }
                self.receive(event)
            }
        } else if !enabled {
            if let observer { center.removeObserver(observer) }
            observer = nil
            turns.removeAll()
            ended.removeAll()
            publish()
        }
    }

    deinit {
        if let observer { center.removeObserver(observer) }
        expiry?.invalidate()
    }

    func receive(_ event: CodexEvent, now: Date = Date()) {
        let id = event.key
        let old = turns[id]
        let waiting = event.kind == .permission && showPermissionRequests
        switch event.kind {
        case .start, .permission, .progress:
            if event.kind == .start {
                ended.removeAll { $0 == id }
            } else if ended.contains(id) {
                return
            }
            guard old != nil || turns.count < 64 else { return }
            turns[id] = Turn(waiting: waiting, expires: now.addingTimeInterval(3600))
        case .stop, .interrupt:
            guard !ended.contains(id) else { return }
            turns.removeValue(forKey: id)
            ended.append(id)
            if ended.count > 128 { ended.removeFirst() }
        }
        publish()
        if event.kind == .stop { onFinish?() }
        if waiting && old?.waiting != true { onPermission?() }
    }

    func expire(at now: Date) {
        turns = turns.filter { $0.value.expires > now }
        publish()
    }

    private func publish() {
        let next = turns.isEmpty ? nil : CodexStatus(count: turns.count, needsPermission: turns.values.contains { $0.waiting })
        if status != next { status = next }
        expiry?.invalidate()
        expiry = nil
        if let deadline = turns.values.map(\.expires).min() {
            let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
                self?.expire(at: Date())
            }
            timer.tolerance = 10
            expiry = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }
}
