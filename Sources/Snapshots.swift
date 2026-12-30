import AppKit

/// Layout check: with the ISLAND_SNAPSHOT_DIR variable the island shows each of its states in turn on
/// sample data, saves snapshots of its own window into that folder, and then quits.
enum Snapshots {
    static let airPodsSample = IslandAlert.Kind.airPods(
        name: "AirPods Pro", data: AirPods(symbol: "airpodspro", left: 92, right: 85, chargingCase: 18, main: nil)
    )

    private typealias WindowImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// A snapshot of its own window as the user sees it (no Screen Recording permission is needed for one's own windows).
    private static let windowImage: WindowImageFn? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(symbol, to: WindowImageFn.self)
    }()

    static func run(model: IslandModel, panel: NSWindow, into dir: String) {
        let track = Track(title: "Midnight City", artist: "M83", album: "Hurry Up, We're Dreaming",
                          duration: 244, elapsed: 97, stamp: Date(), isPlaying: true)
        var steps: ArraySlice<(name: String, action: () -> Void)> = [
            ("01-idle", {}),
            ("02-music", {
                model.media.present(track)
                model.media.setArtwork(sampleArtwork())
            }),
            ("03-music-timer", { model.timer.start(minutes: 25) }),
            ("04-timer", { model.media.present(nil) }),
            ("05-charging", {
                model.timer.cancel()
                model.connectedToPower()
            }),
            ("06-low-battery", { model.show(.lowBattery(percent: 10)) }),
            ("07-volume", {
                model.swipe(.up)
                model.media.present(track)
                model.setOutputSilent(true)
            }),
            ("08-device", {
                model.setOutputSilent(false)
                model.media.present(nil)
                model.show(.device(name: "Headphones", symbol: "headphones"))
            }),
            ("08-airpods", { model.show(airPodsSample) }),
            ("09-timer-done", { model.show(.timerDone) }),
            ("10-expanded-music", {
                model.media.present(track)
                model.media.setArtwork(sampleArtwork())
                model.expand()
            }),
            ("11-expanded-timer", {
                model.media.present(nil)
                model.timer.start(minutes: 10)
            }),
            ("12-expanded-clock", { model.timer.cancel() }),
            ("13-update", { model.collapse(); model.show(.update(version: "1.2")) }),
            ("15-wide-artwork", {
                model.media.present(track)
                model.media.setArtwork(sampleWideArtwork())
                model.expand()
            }),
            ("14-expanded-update", {
                model.media.present(track)
                model.media.setArtwork(sampleArtwork())
                model.pendingUpdate = "1.2"
                model.expand()
            }),
            ("16-music-timer-split", {
                model.pendingUpdate = nil
                model.collapse()
                model.swipe(.up)    // dismisses the update alert still on screen
                model.timer.start(minutes: 25)
            }),
            ("17-swapped", { model.swapActivities() }),
            ("18-download", {
                model.timer.cancel()
                model.media.present(nil)
                model.downloads.preview(DownloadState(count: 1, percent: 42, name: "Xcode_26.xip"))
            }),
            ("19-download-timer", { model.timer.start(minutes: 5) }),
            ("20-expanded-download", { model.expand() }),
            ("21-downloaded", {
                model.collapse()
                model.timer.cancel()
                model.downloads.preview(nil)
                model.show(.downloaded(name: "Xcode_26.xip"))
            }),
            ("22-codex", {
                model.swipe(.up)
                model.codex.receive(CodexEvent(kind: .start, key: "preview"))
            }),
            ("23-codex-split", {
                model.media.present(track)
                model.media.setArtwork(sampleArtwork())
            }),
            ("24-codex-permission", {
                model.codex.showPermissionRequests = true
                model.codex.receive(CodexEvent(kind: .permission, key: "preview"))
            }),
            ("25-codex-expanded", {
                model.timer.start(minutes: 5)
                model.downloads.preview(DownloadState(count: 1, percent: 42, name: "Xcode_26.xip"))
                model.expand()
            }),
            ("26-codex-done", {
                model.collapse()
                model.codex.receive(CodexEvent(kind: .stop, key: "preview"))
            }),
            ("27-shelf-target", {
                model.swipe(.up)
                model.targetFiles(true)
            }),
            ("28-shelf-expanded", {
                model.pointerEntered()
                model.receiveFiles([Bundle.main.bundleURL, Bundle.main.bundleURL.deletingLastPathComponent()])
            }),
            ("29-shelf-compact", {
                model.pointerExited()
                model.collapse()
                model.timer.cancel()
                model.media.present(nil)
                model.downloads.preview(nil)
            }),
        ]
        func step() {
            guard let (name, action) = steps.popFirst() else { return NSApp.terminate(nil) }
            action()
            let delay = name == "05-charging" ? 0.38 : 1.1
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                capture(panel, to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
                step()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { step() }
    }

    private static func capture(_ window: NSWindow, to url: URL) {
        // 8 — this window only, 1 | 8 — without the shadow and at full resolution.
        guard let number = UInt32(exactly: window.windowNumber),
              let image = windowImage?(.null, 8, number, 1 | 8)?.takeRetainedValue(),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        // The window is transparent and the island is black — lay down a background it's visible against.
        context.setFillColor(CGColor(red: 0.45, green: 0.55, blue: 0.7, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard let flattened = context.makeImage() else { return }
        try? NSBitmapImageRep(cgImage: flattened).representation(using: .png, properties: [:])?.write(to: url)
    }

    /// A 16:9 picture with a circle and a frame: cropping or stretching would be obvious.
    private static func sampleWideArtwork() -> NSImage {
        NSImage(size: NSSize(width: 320, height: 180), flipped: false) { rect in
            NSGradient(starting: NSColor(srgbRed: 0.1, green: 0.6, blue: 0.9, alpha: 1),
                       ending: NSColor(srgbRed: 0.95, green: 0.7, blue: 0.1, alpha: 1))?.draw(in: rect, angle: 20)
            NSColor.white.setStroke()
            let frame = NSBezierPath(rect: rect.insetBy(dx: 6, dy: 6)); frame.lineWidth = 4; frame.stroke()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: 110, y: 40, width: 100, height: 100)).fill()
            return true
        }
    }

    private static func sampleArtwork() -> NSImage {
        NSImage(size: NSSize(width: 300, height: 300), flipped: false) { rect in
            NSGradient(starting: NSColor(srgbRed: 0.95, green: 0.35, blue: 0.75, alpha: 1),
                       ending: NSColor(srgbRed: 0.2, green: 0.15, blue: 0.6, alpha: 1))?.draw(in: rect, angle: -60)
            return true
        }
    }
}
