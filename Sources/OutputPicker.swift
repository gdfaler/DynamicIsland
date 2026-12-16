import SwiftUI
import AppKit

/// A native menu keeps keyboard navigation and the selected-device checkmark,
/// even on the island's non-activating panel.
struct OutputPicker: NSViewRepresentable {
    let model: IslandModel

    func makeNSView(context: Context) -> OutputButton {
        let button = OutputButton()
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: "airplayaudio", accessibilityDescription: L("Audio output"))
        button.contentTintColor = .white.withAlphaComponent(0.82)
        button.target = button
        button.action = #selector(OutputButton.showOutputs)
        return button
    }

    func updateNSView(_ button: OutputButton, context: Context) {
        button.model = model
        button.setAccessibilityLabel(L("Audio output"))
        button.toolTip = L("Audio output")
    }
}

final class OutputButton: NSButton {
    weak var model: IslandModel?

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc func showOutputs() {
        guard let model, model.isExpanded else { return }
        model.beginInteraction()
        defer { model.endInteraction() }
        let menu = makeMenu(outputs: AudioMonitor.outputs(), current: AudioMonitor.currentOutput)
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.midX, y: isFlipped ? bounds.maxY : bounds.minY), in: self)
    }

    func makeMenu(outputs: [AudioMonitor.Output], current: UInt32) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: L("Audio output")))
        if outputs.isEmpty {
            menu.addItem(withTitle: L("No audio outputs available"), action: nil, keyEquivalent: "")
        }
        for output in outputs {
            let item = menu.addItem(withTitle: output.name, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: output.symbol, accessibilityDescription: nil)
            item.representedObject = output
            item.state = output.id == current ? .on : .off
        }
        return menu
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard let output = item.representedObject as? AudioMonitor.Output, let model else { return }
        if !AudioMonitor.select(output) {
            model.collapse()
            model.show(.device(name: L("Output unavailable"), symbol: "exclamationmark.triangle"))
        }
    }
}
