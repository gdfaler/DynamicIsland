import SwiftUI
import AppKit

/// The label stays in the left shoulder of the island. The menu lives in AppKit
/// so it has the same keyboard behaviour as the output picker on the other side.
struct PlayerPicker: View {
    @ObservedObject var model: IslandModel
    let compact: Bool
    private var media: NowPlaying { model.media }

    var body: some View {
        HStack(spacing: 4) {
            if let icon = media.activeIcon {
                Image(nsImage: icon).resizable().frame(width: 15, height: 15)
            } else if compact {
                Image(systemName: "music.note")
            }
            if !compact {
                Text(model.showsMusic ? media.activeName : L("Player"))
                    .truncationMode(.tail)
                Image(systemName: media.pinActive ? "pin.fill" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(media.pinActive ? Color.white : Palette.secondary)
            }
        }
        .frame(minWidth: 18, minHeight: min(24, model.notch.height), alignment: .leading)
        .overlay { PlayerMenuButton(model: model) }
    }
}

private struct PlayerMenuButton: NSViewRepresentable {
    let model: IslandModel
    func makeNSView(context: Context) -> PlayerButton {
        let button = PlayerButton()
        button.isBordered = false
        button.sendAction(on: .leftMouseDown)
        button.title = ""
        button.target = button
        button.action = #selector(PlayerButton.openMenu)
        return button
    }

    func updateNSView(_ button: PlayerButton, context: Context) {
        button.model = model
        button.toolTip = L("Choose a player or swipe to switch")
        button.setAccessibilityLabel(L("Player") + ", " + (model.showsMusic ? model.media.activeName : L("Automatic")))
    }

    static func sizeThatFits(_ proposal: ProposedViewSize, nsView: PlayerButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

final class PlayerButton: NSButton {
    weak var model: IslandModel?
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc func openMenu() {
        guard let model, model.isExpanded else { return }
        model.beginInteraction()
        defer { model.endInteraction() }
        makeMenu(model.media).popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY : bounds.minY), in: self)
    }

    func makeMenu(_ media: NowPlaying) -> NSMenu {
        let menu = NSMenu()
        let auto = NSMenuItem(title: L("Automatic"), action: #selector(selectPlayer(_:)), keyEquivalent: "")
        auto.target = self
        auto.state = media.pinnedID == nil ? .on : .off
        menu.addItem(auto)
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: L("Pin player")))
        if !media.pinActive, let missing = media.pinnedName {
            let item = NSMenuItem(title: missing + " · " + L("Unavailable"), action: nil, keyEquivalent: "")
            item.state = .on
            menu.addItem(item)
        }
        for player in media.players {
            guard let track = player.track else { continue }
            let short = String(track.title.prefix(42))
            let title = player.displayName + (short.isEmpty ? "" : " — " + short + (short == track.title ? "" : "…"))
            let item = NSMenuItem(title: title, action: #selector(selectPlayer(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = player.id
            item.state = media.pinnedID == player.id ? .on : .off
            item.toolTip = track.title
            if let image = player.icon?.copy() as? NSImage {
                image.size = NSSize(width: 16, height: 16)
                item.image = image
            }
            menu.addItem(item)
        }
        return menu
    }

    @objc private func selectPlayer(_ item: NSMenuItem) {
        model?.media.pinPlayer(item.representedObject as? String)
    }
}
