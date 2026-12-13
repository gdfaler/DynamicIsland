import AppKit
import SwiftUI

/// A shared, session-only list of references. Never move, copy or delete a user's files.
final class FileShelf: ObservableObject {
    @Published private(set) var files: [URL] = []
    @Published private(set) var index = 0
    private var iconCache: (file: URL, image: NSImage)?

    func icon(for file: URL) -> NSImage {
        if let iconCache, iconCache.file == file { return iconCache.image }
        let icon = NSWorkspace.shared.icon(forFile: file.path)
        iconCache = (file, icon)
        return icon
    }

    var current: URL? { files.indices.contains(index) ? files[index] : nil }

    static func read(_ pasteboard: NSPasteboard) -> [URL] {
        let values = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return values as? [URL] ?? []
    }

    @discardableResult
    func add(_ urls: [URL]) -> Bool {
        let local = urls.filter { $0.isFileURL && ($0.host?.isEmpty != false || $0.host == "localhost") }
        guard let first = local.first else { return false }
        var paths = Set(files.map(\.path))
        let additions = local.filter { paths.insert($0.path).inserted }
        if !additions.isEmpty { files.append(contentsOf: additions) }
        index = files.firstIndex(where: { $0.path == first.path }) ?? 0
        return true
    }

    func step(_ offset: Int) {
        guard !files.isEmpty else { return }
        index = (index + files.count + offset) % files.count
    }

    func remove(_ urls: [URL]) {
        let selected = current
        let removed = Set(urls)
        if let iconCache, removed.contains(iconCache.file) { self.iconCache = nil }
        files.removeAll { removed.contains($0) }
        index = selected.flatMap { files.firstIndex(of: $0) } ?? max(0, min(index, files.count - 1))
    }

    func finishDrag(_ urls: [URL], operation: NSDragOperation) {
        if operation.contains(.copy) { remove(urls) }
    }
}

/// AppKit lets the shelf offer copy only and keep the item when a drop is cancelled.
final class ShelfDragSource: NSView, NSDraggingSource {
    var files: [URL] = []
    weak var shelf: FileShelf?
    private var origin: CGPoint?
    private var inFlight: [URL] = []

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { origin = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { origin = nil }

    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        guard let origin, hypot(point.x - origin.x, point.y - origin.y) >= 3,
              !files.isEmpty, inFlight.isEmpty else { return }
        self.origin = nil
        inFlight = files
        let position = convert(point, from: nil)
        let items = files.map { url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            item.setDraggingFrame(NSRect(x: position.x - 16, y: position.y - 16, width: 32, height: 32),
                                  contents: icon)
            return item
        }
        beginDraggingSession(with: items, event: event, source: self).draggingFormation = .pile
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        shelf?.finishDrag(inFlight, operation: operation)
        inFlight = []
    }
}

private struct ShelfHandle: NSViewRepresentable {
    let shelf: FileShelf
    let files: [URL]

    func makeNSView(context: Context) -> ShelfDragSource { ShelfDragSource() }
    func updateNSView(_ view: ShelfDragSource, context: Context) {
        view.shelf = shelf
        view.files = files
    }
}

struct ShelfPanel: View {
    static let height: CGFloat = 52
    @ObservedObject var shelf: FileShelf

    var body: some View {
        if let file = shelf.current {
            HStack(spacing: 6) {
                HStack(spacing: 9) {
                    Image(nsImage: shelf.icon(for: file))
                        .resizable().frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: file.lastPathComponent)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)
                            .truncationMode(.middle)
                        Text(L("File shelf") + "  ·  \(shelf.index + 1)/\(shelf.files.count)")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit().foregroundStyle(Palette.secondary)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 40)
                .overlay { ShelfHandle(shelf: shelf, files: [file]) }
                .help(file.path)

                if shelf.files.count > 1 {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 15)).foregroundStyle(Color.mint)
                        .frame(width: 30, height: 34)
                        .overlay { ShelfHandle(shelf: shelf, files: shelf.files) }
                        .help(L("Drag all files"))
                        .accessibilityLabel(L("Drag all files"))
                    control("chevron.left", L("Previous file")) { shelf.step(-1) }
                    control("chevron.right", L("Next file")) { shelf.step(1) }
                }
                control("xmark", L("Remove from shelf")) { shelf.remove([file]) }
            }
            .padding(.horizontal, 9)
            .frame(height: 44)
            .background(Palette.chip, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .frame(height: Self.height)
        }
    }

    private func control(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white).frame(width: 24, height: 28)
        }
        .buttonStyle(IslandButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }
}

struct ShelfDropPrompt: View {
    let notchHeight: CGFloat
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "tray.and.arrow.down.fill").foregroundStyle(Color.mint)
            Text(L("Drop files here")).foregroundStyle(.white)
        }
        .font(.system(size: 14, weight: .medium))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.mint.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.mint.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .padding(.horizontal, 16)
        .padding(.top, notchHeight)
        .padding(.bottom, 16)
    }
}
