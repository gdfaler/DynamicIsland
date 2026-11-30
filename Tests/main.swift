// Regression checks without a test framework (Command Line Tools only): `scripts/test.sh`.
// Fakes stand in for the applications, so nothing is scripted and no permission is asked.

import AppKit
import JavaScriptCore
import ScreenCaptureKit

var failures = 0
func check(_ ok: Bool, _ name: String, line: UInt = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(name)") }
}
func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

// MARK: - Artwork follows source, track and URL

final class FakeSource: MediaSource {
    let id: String
    var displayName: String { id }
    var icon: NSImage?
    var track: Track?
    var canSkip = true
    var hint: String?
    var onChange: (() -> Void)?
    var artworkRequests = 0
    init(_ id: String) { self.id = id }
    func set(_ new: Track?) { track = new; onChange?() }
    func start() {}
    func stop() {}
    func togglePlayPause() {}
    func next() {}
    func previous() {}
    func seek(to position: TimeInterval) {}
    func activate() {}
    func loadArtwork(for track: Track, completion: @escaping (NSImage?) -> Void) { artworkRequests += 1; completion(nil) }
}

func song(_ title: String, art: String = "", playing: Bool = true) -> Track {
    Track(title: title, artist: "A", album: "B", duration: 200, elapsed: 10, stamp: Date(), isPlaying: playing,
          artworkURL: art)
}

do {
    let source = FakeSource("spotify")
    var fetched: [(URL, (NSImage?) -> Void)] = []
    let media = NowPlaying(sources: [source]) { fetched.append(($0, $1)) }
    source.set(song("one"))
    check(fetched.isEmpty && source.artworkRequests == 1, "no URL yet: the source is asked")
    source.set(song("one", art: "https://x/1.jpg"))
    check(fetched.map(\.0.absoluteString) == ["https://x/1.jpg"], "a URL arriving after the title is loaded")
    source.set(song("one", art: "https://x/1.jpg", playing: false))
    check(fetched.count == 1, "same artwork is not loaded again")
    source.set(song("two", art: "https://x/2.jpg"))
    let image = NSImage(size: NSSize(width: 4, height: 4))
    if fetched.count == 2 {
        fetched[0].1(image)
        check(media.artwork == nil, "a late reply for the previous artwork is dropped")
        fetched[1].1(image)
        check(media.artwork === image, "the current reply is shown")
    } else {
        check(false, "each new URL is fetched once")
    }
}

// MARK: - Spotify's quick track

do {
    var old = song("one", art: "https://x/1.jpg")
    old.duration = 123
    let same = ScriptablePlayer.quickTrack(title: "one", artist: "A", album: "B", isPlaying: false, previous: old)
    check(same.artworkURL == old.artworkURL && same.duration == 123, "the same track keeps its artwork")
    let other = ScriptablePlayer.quickTrack(title: "two", artist: "A", album: "B", isPlaying: true, previous: old)
    check(other.artworkURL.isEmpty && other.duration == 0, "a new track starts clean")
}

// MARK: - Browser scripts, run against a fake page

func page(_ media: String) -> JSContext {
    let context = JSContext()!
    context.evaluateScript("""
        var media = \(media);
        media.forEach(function(m){ m.play = function(){ this.paused = false; }; m.pause = function(){ this.paused = true; }; });
        var document = { title: 'page', querySelectorAll: function(){ return media; } };
        var navigator = {};
        """)
    return context
}

do {
    let element = "[{paused:false,ended:false,currentTime:5,duration:100,playbackRate:2}]"
    let first = page(element), second = page(element)
    let a = BrowserSource.parse(first.evaluateScript(BrowserSource.readJS).toString())!
    let b = BrowserSource.parse(second.evaluateScript(BrowserSource.readJS).toString())!
    check(!a.elementKey.isEmpty && a.elementKey != b.elementKey, "each element gets its own key")
    check(a.rate == 2, "playback rate is read")
    let again = BrowserSource.parse(first.evaluateScript(BrowserSource.readJS).toString())!
    check(again.elementKey == a.elementKey, "the key is stable")
    let pause = BrowserSource.controlJS(BrowserSource.toggleJS, key: b.elementKey)
    check(first.evaluateScript(pause).toString() == "", "another tab ignores the command")
    check(second.evaluateScript(pause).toString() == "1", "the addressed tab takes it")
    check(!first.evaluateScript("media[0].paused").toBool(), "the first tab keeps playing")
    check(second.evaluateScript("media[0].paused").toBool(), "the second tab is paused")
    check(!pause.contains("\""), "the script nests inside AppleScript")
}

do {
    check(BrowserSource.validKey("abc123") == "abc123", "a normal key passes")
    check(BrowserSource.validKey("a'\"; do shell script") == "", "a key made by the page is rejected")
    check(BrowserSource.validKey("кей") == "", "non-ASCII is rejected")
    check(BrowserSource.validKey(String(repeating: "a", count: 40)) == "", "an oversized key is rejected")
}

do {
    func keyed(_ key: String, _ playing: Bool) -> Track { var t = song(key, playing: playing); t.elementKey = key; return t }
    check(BrowserSource.choose([keyed("a", false), keyed("b", false)], current: "b")?.elementKey == "b",
          "a paused element stays shown")
    check(BrowserSource.choose([keyed("a", true), keyed("b", true)], current: "b")?.elementKey == "b",
          "two playing tabs don't swap")
    check(BrowserSource.choose([keyed("a", true), keyed("b", false)], current: "b")?.elementKey == "a",
          "a playing tab wins over a paused one")
}

// MARK: - Position, speed and seeking

do {
    let start = Date()
    var old = song("one")
    old.stamp = start
    old.rate = 2
    check(abs(old.position(at: start.addingTimeInterval(5)) - 20) < 0.001, "position runs at the playback rate")
    var tick = old
    tick.stamp = start.addingTimeInterval(2)
    tick.elapsed = 14
    check(BrowserSource.merged(old: old, new: tick) == old, "a poll in step changes nothing")
    tick.elapsed = 90
    check(BrowserSource.merged(old: old, new: tick) == tick, "a seek takes the new position")
    var paused = song("one", playing: false)
    paused.stamp = start
    var moved = paused
    moved.elapsed += 2
    moved.stamp = start.addingTimeInterval(3)
    check(BrowserSource.merged(old: paused, new: moved) == moved, "a small seek while paused is seen")
}

// MARK: - Browser source: publishing and commands

final class FakeRunner: ScriptRunning {
    var reply = ""
    var commands: [String] = []
    func run(_ source: String, cached: Bool, completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void) {
        guard cached else { commands.append(source); return completion(nil, -1) }
        let list = NSAppleEventDescriptor.list()
        list.insert(NSAppleEventDescriptor(string: reply), at: 0)
        completion(list, nil)
    }
}

do {
    let runner = FakeRunner()
    func reply(_ cur: Double, playing: Bool = true, key: String = "k1") -> String {
        "{\"t\":\"song\",\"cur\":\(cur),\"dur\":300,\"playing\":\(playing),\"k\":\"\(key)\"}"
    }
    runner.reply = reply(10)
    let source = BrowserSource(.safari, runner: runner, isRunning: { true })
    var changes = 0
    source.onChange = { changes += 1 }
    source.setRunning(true)
    check(changes == 1, "the first reading is published")
    source.poll()
    check(changes == 1, "an unchanged reading is not")
    runner.reply = reply(150)
    source.poll()
    check(changes == 2 && source.track?.elapsed == 150, "a seek in the browser is published")

    source.togglePlayPause()    // the command fails and the page stays as it was
    check(runner.commands.last?.contains("'k1'") == true, "the command names the shown element")
    spin(0.6)
    check(changes == 3, "after a command the state is published even if unchanged")
    spin(0.8)
    check(changes == 3, "only once")

    runner.reply = reply(10, key: "")
    source.poll()
    let sent = runner.commands.count, published = changes
    source.togglePlayPause()
    check(runner.commands.count == sent, "nothing is sent without an element to address")
    check(changes == published + 1, "and the optimistic state is taken back")
    source.setRunning(false)
}

// MARK: - Local player: a failed command

do {
    final class Denied: ScriptRunning {
        func run(_ source: String, cached: Bool, completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void) {
            completion(nil, -1743)
        }
    }
    let player = ScriptablePlayer(.music, runner: Denied(), isRunning: { true })
    var changes = 0
    player.onChange = { changes += 1 }
    player.setRunning(true)
    check(changes == 1 && player.hint != nil, "a refused reading publishes the hint by itself")
    player.togglePlayPause()
    check(changes == 2, "after a failed command the real state is published again")
    player.setRunning(false)
    check(player.hint == nil && changes == 3, "switching off takes the hint away")
}

// MARK: - Browser hint

do {
    final class Refused: ScriptRunning {
        func run(_ source: String, cached: Bool, completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void) {
            completion(nil, -1743)
        }
    }
    let source = BrowserSource(.safari, runner: Refused(), isRunning: { true })
    var changes = 0
    source.onChange = { changes += 1 }
    source.setRunning(true)
    check(changes == 1 && source.hint != nil, "a missing permission is announced")
    source.setRunning(false)
    check(source.hint == nil && changes == 2, "and withdrawn with the feature")
}

// MARK: - Several players on one page

do {
    func shown(_ media: String) -> Double { BrowserSource.parse(page(media).evaluateScript(BrowserSource.readJS).toString())!.duration }
    func element(_ duration: Int, paused: Bool, muted: Bool = false) -> String {
        "{paused:\(paused),ended:false,currentTime:5,duration:\(duration),muted:\(muted),volume:1,playbackRate:1}"
    }
    check(shown("[\(element(1000, paused: true)),\(element(100, paused: false))]") == 100, "playing beats a longer paused one")
    check(shown("[\(element(100, paused: false)),\(element(30, paused: false))]") == 100, "among playing ones the longest")
    check(shown("[\(element(100, paused: true)),\(element(900, paused: false, muted: true))]") == 100,
          "a muted loop doesn't hide the paused video")
    check(shown("[\(element(900, paused: false, muted: true))]") == 900, "a muted video alone is still shown")
    let finished = "{paused:true,ended:true,currentTime:900,duration:900,volume:1}"
    check(shown("[\(finished),\(element(100, paused: false, muted: true))]") == 100, "a finished clip ranks last")
}

// MARK: - Update check answers

do {
    let url = URL(string: "https://api.github.com/x")!
    func answer(_ status: Int, _ body: String) -> Result<UpdateChecker.Release?, Error> {
        UpdateChecker.interpret(data: Data(body.utf8),
                                response: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil),
                                error: nil, current: "1.0")
    }
    func failed(_ result: Result<UpdateChecker.Release?, Error>) -> Bool { if case .failure = result { return true }; return false }
    let release = "{\"tag_name\":\"v2.0\",\"html_url\":\"https://github.com/x\"}"
    for status in [403, 404, 429, 500] { check(failed(answer(status, "{\"message\":\"no\"}")), "HTTP \(status) is a failure") }
    check(failed(answer(200, "<html>")), "HTML is a failure")
    check(failed(answer(500, release)), "the status counts even with a readable body")
    check((try? answer(200, release).get())??.version == "2.0", "a newer release is found")
    if case .success(nil) = answer(200, release.replacingOccurrences(of: "v2.0", with: "v1.0")) {} else {
        check(false, "the same version means up to date")
    }
}

// MARK: - The installer script, with stand-ins for open, pgrep and codesign

do {
    let files = FileManager.default
    func install(opens: Bool = true, stays: Bool = true, copyable: Bool = true, quits: Bool = true)
        -> (version: String, leftovers: [String], log: String, status: Int32) {
        let root = files.temporaryDirectory.appendingPathComponent("island тест \(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        let app = root.appendingPathComponent("Apps/DynamicIsland.app")
        let work = root.appendingPathComponent("DynamicIslandUpdate-1")
        let new = work.appendingPathComponent("DynamicIsland.app")
        let tools = root.appendingPathComponent("tools")
        for folder in [app, new, tools] { try! files.createDirectory(at: folder, withIntermediateDirectories: true) }
        try! "old".write(to: app.appendingPathComponent("version"), atomically: true, encoding: .utf8)
        try! "new".write(to: new.appendingPathComponent("version"), atomically: true, encoding: .utf8)
        func tool(_ name: String, _ body: String) {
            let file = tools.appendingPathComponent(name)
            try! "#!/bin/sh\n\(body)\n".write(to: file, atomically: true, encoding: .utf8)
            try! files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        // The "new app" is a sleep process; the stand-in pgrep reports it while it lives.
        let pidFile = root.appendingPathComponent("pid").path
        tool("open", """
            [ "$1" = -n ] && shift
            grep -q old "$1/version" && exit 0
            [ \(opens ? 1 : 0) = 1 ] || exit 1
            sleep \(stays ? "5" : "0.3") >/dev/null 2>&1 &
            echo $! > "\(pidFile)"
            """)
        tool("pgrep", """
            p=$(cat "\(pidFile)" 2>/dev/null) && kill -0 "$p" 2>/dev/null && echo "$p"
            """)
        tool("codesign", "exit \(copyable ? 0 : 1)")
        let script = root.appendingPathComponent("swap.sh")
        try! SelfUpdater.swapScript.write(to: script, atomically: true, encoding: .utf8)
        let old = Process()    // stands for the running app
        old.executableURL = URL(fileURLWithPath: "/bin/sleep")
        old.arguments = [quits ? "0" : "30"]
        try! old.run()
        if quits { old.waitUntilExit() }
        defer { if !quits { old.terminate() } }
        let log = root.appendingPathComponent("log")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, String(old.processIdentifier), new.path, app.path, work.path]
        process.environment = ["PATH": "\(tools.path):/usr/bin:/bin", "ISLAND_UPDATE_LOG": log.path,
                               "ISLAND_QUIT_TRIES": "3", "ISLAND_LAUNCH_TRIES": "2", "ISLAND_SETTLE": "1"]
        try! process.run()
        process.waitUntilExit()
        let version = (try? String(contentsOf: app.appendingPathComponent("version"), encoding: .utf8)) ?? "missing"
        let leftovers = (try! files.contentsOfDirectory(atPath: app.deletingLastPathComponent().path))
            .filter { $0 != "DynamicIsland.app" } + (files.fileExists(atPath: work.path) ? ["work"] : [])
        return (version, leftovers, (try? String(contentsOf: log, encoding: .utf8)) ?? "", process.terminationStatus)
    }
    let good = install()
    check(good.version == "new" && good.status == 0 && good.leftovers.isEmpty, "a good update replaces the app: \(good)")
    for (name, result) in [("open fails", install(opens: false)), ("new one dies", install(stays: false)),
                           ("copy is bad", install(copyable: false)), ("old one keeps running", install(quits: false))] {
        check(result.version == "old" && result.status == 1 && result.leftovers.isEmpty && !result.log.isEmpty,
              "\(name): the old version stays: \(result)")
    }
}

// MARK: - Capture retry

do {
    func stream(_ code: Int) -> NSError { NSError(domain: SCStreamErrorDomain, code: code) }
    let now = Date()
    for code in [-3801, -3817] {
        var retry = CaptureRetry()
        check(retry.failed(stream(code), at: now) == nil, "no retry after a refusal \(code)")
        check(!retry.allows(at: now.addingTimeInterval(3600)), "stays off \(code)")
        retry.reset()
        check(retry.allows(at: now), "a fresh request is allowed again")
    }
    var retry = CaptureRetry()
    let delays = (0..<8).map { _ in retry.failed(stream(-3815), at: now) ?? -1 }
    check(delays == [1, 2, 4, 8, 16, 32, 60, 60], "the pause grows and is capped")
    check(!retry.allows(at: now.addingTimeInterval(59)) && retry.allows(at: now.addingTimeInterval(60)), "waits it out")
    retry.started(at: now)
    check(retry.failed(stream(-3815), at: now.addingTimeInterval(31)) == 1, "a healthy run resets the pause")
}

// MARK: - Split island

do {
    let both = Activity.arrange(live: [.timer, .music], promoted: nil)
    check(both.primary == .music && both.secondary == .timer, "music stays, the timer detaches")
    let swapped = Activity.arrange(live: [.timer, .music], promoted: .timer)
    check(swapped.primary == .timer && swapped.secondary == .music, "a tapped bubble takes the island")
    let gone = Activity.arrange(live: [.music], promoted: .timer)
    check(gone.primary == .music && gone.secondary == nil, "a finished activity is not kept in front")
    let three = Activity.arrange(live: [.download, .timer, .music], promoted: .download)
    check(three.primary == .download && three.secondary == .music, "the rest keep their order")
    check(Activity.arrange(live: [], promoted: .music).primary == nil, "nothing live, nothing shown")
}

// MARK: - The bubble choice and hover

do {
    let choice = ActivityChoice()
    choice.promoted = .timer
    choice.expire(live: [.timer, .music])
    check(choice.promoted == .timer, "a choice lasts while its activity does")
    choice.expire(live: [.music])
    check(choice.promoted == nil, "and ends with it")

    var rest = HoverRest()
    check(!rest.release(at: .zero), "nothing held, nothing to re-arm")
    rest.hold(at: CGPoint(x: 100, y: 10))
    check(!rest.release(at: CGPoint(x: 100, y: 10)), "the island resized under a still cursor")
    check(!rest.release(at: CGPoint(x: 104, y: 12)), "jitter after a click")
    check(rest.release(at: CGPoint(x: 80, y: 10)) && !rest.isHolding, "a real move arms once")
    check(!rest.release(at: CGPoint(x: 60, y: 10)), "only once")
}

// MARK: - Swipes

do {
    var swipe = SwipeRecognizer()
    check(swipe.move(dx: 100, dy: 0) == nil, "a gesture not seen from its start is ignored")
    swipe.begin()
    check(swipe.move(dx: -25, dy: 3) == nil, "short travel is not a swipe yet")
    check(swipe.move(dx: -25, dy: 3) == .left, "travel adds up")
    check(swipe.move(dx: -80, dy: 0) == nil, "one swipe per gesture")
    swipe.begin()
    check(swipe.move(dx: 60, dy: 0) == .right, "right")
    swipe.begin()
    check(swipe.move(dx: 0, dy: -60) == .up, "up")
    swipe.begin()
    check(swipe.move(dx: 0, dy: 60) == .down, "down")
    swipe.begin()
    check(swipe.move(dx: 50, dy: 45) == nil, "a diagonal is ignored")
    swipe.begin()
    swipe.end()
    check(swipe.move(dx: 90, dy: 0) == nil, "nothing after the end")
}

// MARK: - Downloads

func published(_ kind: Any?, _ name: String, total: Int64 = 100) -> Progress {
    let progress = Progress(parent: nil, userInfo: nil)
    progress.kind = .file
    if let kind { progress.setUserInfoObject(kind, forKey: .fileOperationKindKey) }
    progress.setUserInfoObject(URL(fileURLWithPath: "/tmp/" + name), forKey: .fileURLKey)
    progress.totalUnitCount = total
    return progress
}

do {
    check(DownloadMonitor.displayName(URL(fileURLWithPath: "/d/a.zip.download")) == "a.zip", "Safari suffix")
    check(DownloadMonitor.displayName(URL(fileURLWithPath: "/d/Unconfirmed 7.crdownload")) == "", "placeholder name")
    let monitor = DownloadMonitor()
    var finished: [String] = []
    monitor.onFinish = { finished.append($0) }
    check(monitor.track(published(Progress.FileOperationKind.copying, "c")) == nil, "copying is not a download")
    check(monitor.track(published(nil, "n")) == nil, "no operation kind")
    // From another process the kind arrives as a plain string.
    let first = published("NSProgressFileOperationKindDownloading", "one.zip.download")
    let endFirst = monitor.track(first)
    check(monitor.state == DownloadState(count: 1, percent: 0, name: "one.zip"), "a download appears")
    first.completedUnitCount = 50
    check(monitor.state?.percent == 50, "progress follows")
    let second = published(Progress.FileOperationKind.receiving, "two")
    let endSecond = monitor.track(second)
    check(monitor.state == DownloadState(count: 2, percent: 25, name: "two"), "two downloads average")
    endSecond?()
    check(finished.isEmpty, "withdrawn unfinished: no announcement")
    first.completedUnitCount = 100
    endFirst?()
    check(finished == ["one.zip"] && monitor.state == nil, "a finished one is announced")
    endFirst?()
    check(finished.count == 1, "only once")
    let cancelled = published(Progress.FileOperationKind.downloading, "x")
    let endCancelled = monitor.track(cancelled)
    cancelled.completedUnitCount = 100
    cancelled.cancel()
    endCancelled?()
    check(finished.count == 1, "cancelled: no announcement")
    let unknown = monitor.track(published(Progress.FileOperationKind.downloading, "u", total: -1))
    check(monitor.state != nil && monitor.state?.percent == nil, "unknown size has no percentage")
    unknown?()
}

// MARK: - Timer length for the ring

do {
    let timer = CountdownTimer()
    timer.start(minutes: 2)
    check(timer.total == 120, "total set")
    timer.add(minutes: 1)
    check(timer.total == 180 && timer.seconds == 180, "total grows with +1 min")
    timer.cancel()
    check(timer.total == 0, "cleared")
}

print(failures == 0 ? "All checks passed" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
