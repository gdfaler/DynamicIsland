import SwiftUI

/// Keep the selected monitor stable while the ordering and membership of
/// NSScreen.screens change. A disconnected monitor keeps its saved overrides.
final class DisplaySelection: ObservableObject {
    @Published var id = ""
    @Published private(set) var screens = NSScreen.screens

    func refresh() {
        let current = NSScreen.screens
        if !current.contains(where: { $0.uuid == id }) { id = "" }
        screens = current
    }

    func name(_ screen: NSScreen) -> String {
        let duplicates = screens.filter { $0.localizedName == screen.localizedName }
        guard duplicates.count > 1, let index = duplicates.firstIndex(of: screen) else { return screen.localizedName }
        return screen.localizedName + " · " + String(index + 1)
    }
}

struct MonitorSettings: View {
    @ObservedObject var settings: Settings
    let id: String
    let notched: Bool

    private var profile: DisplayProfile { settings.profiles[id] ?? DisplayProfile() }

    private func field<Value>(_ path: WritableKeyPath<DisplayProfile, Value>) -> Binding<Value> {
        Binding(get: { profile[keyPath: path] }, set: { value in
            var changed = profile
            changed[keyPath: path] = value
            settings.setProfile(changed, for: id)
        })
    }

    private func activity(_ kind: Activity, _ name: String) -> some View {
        SettingToggle(title: name, detail: nil, isOn: Binding(get: {
            !profile.hidden.contains(kind)
        }, set: { show in
            var changed = profile
            if show { changed.hidden.remove(kind) } else { changed.hidden.insert(kind) }
            settings.setProfile(changed, for: id)
        }))
    }

    private func option(_ name: String, _ path: WritableKeyPath<DisplayProfile, Bool?>) -> some View {
        Picker(name, selection: field(path)) {
            Text(L("Use default")).tag(Bool?.none)
            Text(L("On")).tag(Optional(true))
            Text(L("Off")).tag(Optional(false))
        }
    }

    var body: some View {
        Section {
            Picker(L("Size"), selection: field(\.scale)) {
                Text(L("Use default")).tag(Double?.none)
                if !notched { Text(L("Automatic")).tag(Optional(0.0)) }
                ForEach(notched ? [1.0, 1.1, 1.25, 1.5] : [1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { value in
                    Text("\(Int((value * 100).rounded())) %").tag(Optional(value))
                }
            }
            if !notched {
                Picker(L("Look"), selection: field(\.style)) {
                    Text(L("Use default")).tag(VirtualStyle?.none)
                    Text(L("Hidden until needed")).tag(Optional(VirtualStyle.hidden))
                    Text(L("Always visible")).tag(Optional(VirtualStyle.pill))
                    Text(L("Always visible, expand on click")).tag(Optional(VirtualStyle.clickPill))
                }
            }
            if notched || (profile.style ?? settings.virtualStyle) != .clickPill {
                option(L("Expand on hover"), \.hover)
            }
            option(L("Show in fullscreen"), \.fullscreen)
        }
        Section {
            activity(.music, L("Music"))
            activity(.timer, L("Timer"))
            activity(.download, L("Download progress"))
            activity(.codex, L("Codex activity"))
            activity(.shelf, L("File shelf"))
        } header: {
            Text(L("Activities on this display"))
        } footer: {
            Text(L("These choices apply to this display only. Enable the corresponding features in Music and Activities."))
        }
        Section {
            Button(L("Reset this display")) { settings.setProfile(DisplayProfile(), for: id) }
                .disabled(profile == DisplayProfile())
        }
    }
}
