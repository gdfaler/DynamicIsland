// Download progress, from the file progress that applications publish to the system (what the Finder and the Dock
// draw on a downloading file). Nothing in the folder is listed or read.

import Foundation
import Combine

struct DownloadState: Equatable {
    var count: Int
    /// Whole percent across all downloads; nil when none of them knows its size.
    var percent: Int?
    /// The newest download's file name; empty when the application only has a placeholder one.
    var name: String

    var fraction: Double? { percent.map { Double($0) / 100 } }
}

final class DownloadMonitor: ObservableObject {
    @Published private(set) var state: DownloadState?
    /// A download ran to its end (not cancelled).
    var onFinish: ((String) -> Void)?

    private struct Item {
        var id: UUID
        var progress: Progress
        var name: String
        var watch: NSKeyValueObservation
    }

    private var items: [Item] = []
    private let subscribe: (@escaping Progress.PublishingHandler) -> () -> Void
    private var unsubscribe: (() -> Void)?
    private var subscriptionID: UUID?

    init(folder: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) {
        subscribe = { handler in
            let token = Progress.addSubscriber(forFileURL: folder, withPublishingHandler: handler)
            return { Progress.removeSubscriber(token) }
        }
    }

    init(subscribe: @escaping (@escaping Progress.PublishingHandler) -> () -> Void) {
        self.subscribe = subscribe
    }

    deinit { unsubscribe?() }

    func setEnabled(_ on: Bool) {
        if on, subscriptionID == nil {
            let id = UUID()
            subscriptionID = id
            unsubscribe = subscribe { [weak self] progress in self?.track(progress, subscription: id) }
        } else if !on, let cancel = unsubscribe {
            // Removing a subscriber may synchronously withdraw all its published progress objects.
            subscriptionID = nil
            unsubscribe = nil
            items = []
            cancel()
            publish()
        }
    }

    /// Follows one published progress; the returned closure is called when it's withdrawn.
    /// Returns nil for anything that isn't a download.
    private func track(_ progress: Progress, subscription: UUID) -> Progress.UnpublishingHandler? {
        // A progress received from another process carries these only in `userInfo`.
        let raw = progress.userInfo[.fileOperationKindKey]
        let kind = (raw as? Progress.FileOperationKind) ?? (raw as? String).map { Progress.FileOperationKind($0) }
        guard kind == .downloading || kind == .receiving else { return nil }
        let id = UUID()
        let name = Self.displayName(progress.userInfo[.fileURLKey] as? URL)
        let watch = progress.observe(\.fractionCompleted) { [weak self] _, _ in
            Self.onMain { self?.publish() }
        }
        Self.onMain { [weak self] in
            guard let self, self.subscriptionID == subscription else { return }
            self.items.append(Item(id: id, progress: progress, name: name, watch: watch))
            self.publish()
        }
        return { @Sendable [weak self] in
            Self.onMain {
                guard let self, self.subscriptionID == subscription,
                      let index = self.items.firstIndex(where: { $0.id == id }) else { return }
                let item = self.items.remove(at: index)
                self.publish()
                if !item.progress.isCancelled, item.progress.fractionCompleted >= 0.999 { self.onFinish?(item.name) }
            }
        }
    }

    /// For the layout snapshots.
    func preview(_ state: DownloadState?) {
        self.state = state
    }

    private func publish() {
        let known = items.filter { !$0.progress.isIndeterminate }
        let percent = known.isEmpty ? nil
            : Int((known.reduce(0) { $0 + min(max($1.progress.fractionCompleted, 0), 1) } / Double(known.count)) * 100)
        let new = items.last.map { DownloadState(count: items.count, percent: percent, name: $0.name) }
        if new != state { state = new }
    }

    /// "photo.zip.download" (Safari) → "photo.zip"; Chrome's "Unconfirmed 123.crdownload" says nothing.
    static func displayName(_ url: URL?) -> String {
        guard var url else { return "" }
        if ["download", "crdownload", "part"].contains(url.pathExtension.lowercased()) { url.deletePathExtension() }
        let name = url.lastPathComponent
        return name.hasPrefix("Unconfirmed ") ? "" : name
    }

    private static func onMain(_ work: @escaping () -> Void) {
        Thread.isMainThread ? work() : DispatchQueue.main.async(execute: work)
    }
}
