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
    var seeks: [TimeInterval] = []
    init(_ id: String) { self.id = id }
    func set(_ new: Track?) { track = new; onChange?() }
    func start() {}
    func stop() {}
    func togglePlayPause() {}
    func next() {}
    func previous() {}
    func seek(to position: TimeInterval) { seeks.append(position) }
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

// MARK: - Latency, ordering and stale replies

do {
    let a = FakeSource("A"), b = FakeSource("B")
    let player = NowPlaying(sources: [a, b])
    a.set(song("one"))
    player.togglePlayPause()
    player.seek(to: 130)
    check(player.track?.isPlaying == false && player.track?.elapsed == 130,
          "seeking before pause confirmation preserves the pause")
    b.set(song("other", playing: false))
    check(player.track?.elapsed == 130, "another source cannot roll back pending controls")
    player.togglePlayPause()
    check(player.track?.isPlaying == true && player.track?.elapsed == 130, "rapid resume keeps the new position")
    let scrub = ScrubSession()
    a.seeks = []
    for i in 0...60 {
        scrub.move(to: Double(i) / 60, in: player, final: i == 60, now: Double(i) / 60)
    }
    check(a.seeks.first == 0 && a.seeks.last == 200 && a.seeks.count <= 10 && a.seeks.count > 2,
          "first seek is immediate and final position is exact with bounded traffic")
    check(scrub.position == nil, "the release clears the local preview")
    a.seeks = []
    scrub.move(to: 0.1, in: player, final: false, now: 4)
    scrub.move(to: 0.1, in: player, final: true, now: 4.01)
    check(a.seeks == [20], "a tap sends only one command")
    a.seeks = []
    scrub.move(to: 0.1, in: player, final: false, now: 4.5)
    scrub.move(to: 0.1, in: player, final: true, now: 7.5)
    check(a.seeks == [20, 20], "a long hold while playing commits the exact release position")
    a.seeks = []
    scrub.move(to: 0.2, in: player, final: false, now: 8)
    a.set(song("replacement"))
    scrub.move(to: 0.9, in: player, final: true, now: 8.05)
    check(a.seeks == [40] && scrub.position == nil, "release after a track change cannot seek its replacement")
    player.seek(to: .infinity)
    check(a.seeks == [40], "non-finite seeks are rejected")
}

do {
    let one = FakeSource("x"), two = FakeSource("y")
    var jobs = ScriptJobs()
    var result: [Int] = []
    jobs.append(.read) { result.append(0) }
    jobs.append(.seek(ObjectIdentifier(one))) { result.append(1) }
    jobs.append(.read) { result.append(2) }
    jobs.append(.seek(ObjectIdentifier(one))) { result.append(3) }
    jobs.append(.control) { result.append(4) }
    jobs.append(.seek(ObjectIdentifier(one))) { result.append(5) }
    jobs.append(.seek(ObjectIdentifier(two))) { result.append(6) }
    while let next = jobs.next() { next() }
    check(result == [3, 4, 5, 6, 0, 2], "only adjacent seeks coalesce, controls go first and reads stay ordered")
}

do {
    let context = page("[{paused:true,ended:false,currentTime:22,duration:98,playbackRate:1}]")
    let key = BrowserSource.parse(context.evaluateScript(BrowserSource.readJS).toString())!.elementKey
    let seek = BrowserSource.controlJS(BrowserSource.seekJS(0), key: key)
    check(context.evaluateScript(seek).toString() == "1", "paused player accepts a seek to zero")
    let start = BrowserSource.parse(context.evaluateScript(BrowserSource.readJS).toString())
    check(start?.elapsed == 0 && start?.elementKey == key, "the first frame remains addressable")
    let toggle = BrowserSource.controlJS(BrowserSource.toggleJS, key: key)
    check(context.evaluateScript(toggle).toString() == "1" && !context.evaluateScript("media[0].paused").toBool(),
          "play works on the first frame after scrubbing")
    check(context.evaluateScript(toggle).toString() == "1", "pause before the first audio frame")
    let paused = BrowserSource.parse(context.evaluateScript(BrowserSource.readJS).toString())
    check(paused?.elementKey == key && paused?.isPlaying == false && paused?.elapsed == 0,
          "an immediate pause after resuming from zero keeps the player visible")
}

final class DeferredScripts: ScriptRunning {
    typealias Reply = (NSAppleEventDescriptor?, Int?) -> Void
    var reads: [Reply] = []
    var readScripts: [String] = []
    var controls: [(String, Reply)] = []
    func run(_ source: String, cached: Bool, completion: @escaping Reply) {
        if cached { readScripts.append(source); reads.append(completion) } else { controls.append((source, completion)) }
    }
    func answer(_ index: Int, playing: Bool, tab: Int32 = 8) {
        let list = NSAppleEventDescriptor.list()
        let row = NSAppleEventDescriptor.list()
        row.insert(NSAppleEventDescriptor(int32: 2), at: 1)
        row.insert(NSAppleEventDescriptor(int32: tab), at: 2)
        row.insert(NSAppleEventDescriptor(string: #"{"t":"test","k":"player7","dur":120,"cur":22,"playing":\#(playing)}"#), at: 3)
        list.insert(row, at: 1)
        reads[index](list, nil)
    }
}

// MARK: - Buffering and seek confirmation

do {
    let context = page("[{paused:false,ended:false,currentTime:61.25,duration:90,playbackRate:2,seeking:true,readyState:4}]")
    func read(_ js: String = "") -> Track {
        context.evaluateScript(js)
        return BrowserSource.parse(context.evaluateScript(BrowserSource.readJS).toString())!
    }
    let seeking = read()
    check(seeking.isPlaying && !seeking.isAdvancing && seeking.position(at: seeking.stamp.addingTimeInterval(4)) == 61.25,
          "a seek holds the clock even if the old buffered range still reports enough data")
    var waiting = read("media[0].seeking=false;media[0].readyState=2")
    waiting.stamp = seeking.stamp.addingTimeInterval(2)
    check(waiting.isBuffering && BrowserSource.merged(old: seeking, new: waiting) == seeking,
          "waiting for future frames keeps the position without repeated notifications")
    var resumed = read("media[0].currentTime=61.34;media[0].readyState=3")
    resumed.stamp = waiting.stamp.addingTimeInterval(1)
    let shown = BrowserSource.merged(old: waiting, new: resumed)
    check(shown.isAdvancing && abs(shown.position(at: resumed.stamp.addingTimeInterval(1)) - 63.34) < 0.001,
          "the first playable frame restarts the clock at the true media position and rate")
    let paused = read("media[0].paused=true;media[0].readyState=1")
    check(!paused.isPlaying && !paused.isBuffering, "a deliberate pause stops buffering checks")
    var late = resumed
    late.stamp = resumed.stamp.addingTimeInterval(2)
    late.elapsed += 2.75
    check(BrowserSource.merged(old: resumed, new: late) == late, "a brief stall between polls is corrected")
}

do {
    let runner = DeferredScripts()
    let source = BrowserSource(.safari, runner: runner, isRunning: { true })
    let player = NowPlaying(sources: [source])
    source.setRunning(true)
    runner.answer(0, playing: true)
    player.seek(to: 82)
    let pending = player.track!
    check(pending.isPlaying && player.isLive && pending.position(at: pending.stamp.addingTimeInterval(5)) == 82,
          "a pending web seek holds the requested time without switching to pause")
    runner.controls.first?.1(NSAppleEventDescriptor(string: "1"), nil)
    spin(0.28)
    let waiting = NSAppleEventDescriptor(string: #"{"t":"test","k":"player7","cur":82,"dur":120,"playing":true,"buffering":true}"#)
    if runner.reads.count == 2 {
        check(runner.readScripts[1].contains("tab 8 of window 2") && !runner.readScripts[1].contains("repeat with w"),
              "seek confirmation checks only the addressed tab")
        runner.reads[1](waiting, nil)
        spin(0.46)
        check(runner.reads.count == 3 && player.track?.isBuffering == true, "a stalled player is checked promptly")
        player.seek(to: 95)
        if runner.reads.count == 3 { runner.reads[2](waiting, nil) }
        check(player.track?.elapsed == 95, "a late buffering probe cannot undo the next seek")
        player.togglePlayPause()
        runner.controls.last?.1(NSAppleEventDescriptor(string: "1"), nil)
        spin(0.28)
        check(player.track?.isPlaying == false && player.track?.elapsed == 95, "pause during a stall preserves the target")
    } else { check(false, "a browser seek must get a confirmation") }
    source.setRunning(false)
}

do {
    let runner = DeferredScripts()
    let source = BrowserSource(.chrome, runner: runner, isRunning: { true })
    source.setRunning(true)
    runner.answer(0, playing: true)
    source.poll(verifySeek: true)
    runner.reads[1](.init(string: #"{"t":"other","k":"other","playing":true,"cur":18}"#), nil)
    check(source.track?.elementKey == "player7" && runner.reads.count == 3,
          "a tab that moved triggers rediscovery without publishing a different element")
    if runner.reads.count == 3 { runner.answer(2, playing: true, tab: 5) }
    source.setRunning(false)
}

do {
    let runner = DeferredScripts()
    let source = BrowserSource(.safari, runner: runner, isRunning: { true })
    let player = NowPlaying(sources: [source])
    source.setRunning(true)
    runner.answer(0, playing: true)
    source.poll()
    source.poll()
    check(runner.reads.count == 2, "never stack duplicate browser scans")
    player.togglePlayPause()
    if let command = runner.controls.first?.0 {
        let direct = command.range(of: "tab 8 of window 2")
        let scan = command.range(of: "repeat with w in windows")
        check(direct != nil && scan != nil && direct!.lowerBound < scan!.lowerBound,
              "try the selected tab before scanning")
        check(command.components(separatedBy: "==='player7'").count == 3, "both routes verify the element key")
    } else { check(false, "a pause command should have been issued") }
    runner.answer(1, playing: true, tab: 3)
    check(player.track?.isPlaying == false, "a stale scan cannot undo the pause")
    if let toggle = runner.controls.first { toggle.1(NSAppleEventDescriptor(string: "1"), nil) }
    player.seek(to: 12)
    player.seek(to: 45)
    for pair in runner.controls.dropFirst() { pair.1(NSAppleEventDescriptor(string: "1"), nil) }
    spin(0.28)
    check(runner.reads.count == 3, "one reconciliation after a burst of controls")
    source.setRunning(false)
    if runner.reads.count > 2 { runner.answer(2, playing: true) }
    check(player.track == nil, "a late answer does not restore a disabled browser")
}

do {
    let runner = DeferredScripts()
    let source = ScriptablePlayer(.spotify, runner: runner, isRunning: { true })
    let player = NowPlaying(sources: [source])
    func native(_ playing: Bool) -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        let fields: [NSAppleEventDescriptor] = [.init(string: "Song"), .init(string: "Artist"), .init(string: ""),
            .init(int32: 120000), .init(int32: 12), .init(boolean: playing), .init(string: "spotify:track:abc"),
            .init(string: "")]
        for (index, field) in fields.enumerated() { list.insert(field, at: index + 1) }
        return list
    }
    source.setRunning(true)
    runner.reads[0](native(true), nil)
    player.togglePlayPause()
    player.seek(to: 40)
    if runner.controls.count == 2 {
        let seek = runner.controls[1].0
        check(seek.contains(#"if (id of current track as text) is "spotify:track:abc" then set player position"#),
              "a queued seek checks the native track ID at execution")
        runner.controls[0].1(nil, nil)
        runner.controls[1].1(nil, -1708)
        check(player.track?.isPlaying == false && runner.reads.count == 2,
              "a failed seek after a pause requests current state without restoring the old playing state")
        if runner.reads.count == 2 { runner.reads[1](native(false), nil) }
        check(player.track?.isPlaying == false && player.track?.elapsed == 12,
              "an unsuccessful seek restores the player position and keeps the pause")
    } else { check(false, "native controls reach the runner") }
    source.setRunning(false)
}

do {
    let runner = DeferredScripts()
    let source = BrowserSource(.chrome, runner: runner, isRunning: { true })
    source.setRunning(true)
    runner.answer(0, playing: true)
    source.next()
    runner.controls.first?.1(NSAppleEventDescriptor(string: "1"), nil)
    spin(0.28)
    if runner.reads.count == 2 { runner.answer(1, playing: true) }
    spin(0.86)
    check(runner.reads.count == 3, "an unchanged title after Next gets one follow-up while the new page loads")
    source.setRunning(false)
}

do {
    let x = AudioMonitor.Output(id: 1, uid: "built-in", name: "Speakers", symbol: "laptopcomputer")
    let y = AudioMonitor.Output(id: 2, uid: "phones", name: "Headphones", symbol: "headphones")
    let stale = AudioMonitor.Output(id: 2, uid: "old", name: "Old", symbol: "display")
    var selected: [UInt32] = []
    func choose(_ output: AudioMonitor.Output) -> Bool {
        AudioMonitor.select(output, available: [x, y], current: 1, set: { selected.append($0); return true })
    }
    check(choose(x) && selected.isEmpty, "the current output is a no-op")
    check(!choose(stale) && selected.isEmpty, "do not route to an unrelated device with a recycled ID")
    check(choose(y) && selected == [2], "only the selected output changes")
    check(!AudioMonitor.select(y, available: [x,y], current: 1, set: { _ in false }), "report an unavailable output")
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

// MARK: - Artwork colors on the five visualizer bars

do {
    func palette(_ a: NSColor, _ b: NSColor) -> [NSColor] {
        let cover = NSImage(size: NSSize(width: 96, height: 96), flipped: false) { _ in
            a.setFill()
            NSRect(x: 0, y: 0, width: 96, height: 96).fill()
            b.setFill()
            NSRect(x: 48, y: 0, width: 48, height: 96).fill()
            return true
        }
        let fill = BlurredArtwork.make(from: cover)!
        let pixels = NSBitmapImageRep(cgImage: fill.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
        return [0.1, 0.3, 0.5, 0.7, 0.9].map { x in
            // The source bytes are already sRGB. colorAt can relabel them as calibrated RGB.
            var rgba = [Int](repeating: 0, count: pixels.samplesPerPixel)
            pixels.getPixel(&rgba, atX: Int(x * Double(pixels.pixelsWide)), y: pixels.pixelsHigh - 3)
            return NSColor(srgbRed: CGFloat(rgba[0]) / 255, green: CGFloat(rgba[1]) / 255,
                           blue: CGFloat(rgba[2]) / 255, alpha: 1)
        }
    }
    let neutral = palette(.black, .white)
    check(neutral.allSatisfy { $0.saturationComponent < 0.01 }, "grayscale artwork remains neutral")
    check(zip(neutral, neutral.dropFirst()).allSatisfy { $0.brightnessComponent < $1.brightnessComponent },
          "a hard edge becomes a smooth gradient across the five bars")
    let black = palette(.black, .black)
    check(black.allSatisfy { (0.28...0.33).contains($0.brightnessComponent) && $0.saturationComponent < 0.01 },
          "a nearly invisible cover gets a restrained neutral lift")
    for color in [NSColor(srgbRed: 0.02, green: 0.06, blue: 0.31, alpha: 1),
                  NSColor(srgbRed: 0.55, green: 0.01, blue: 0.02, alpha: 1),
                  NSColor(srgbRed: 0.32, green: 0.28, blue: 0.24, alpha: 1)] {
        check(palette(color, color).allSatisfy {
            abs($0.redComponent - color.redComponent) < 0.01 &&
            abs($0.greenComponent - color.greenComponent) < 0.01 &&
            abs($0.blueComponent - color.blueComponent) < 0.01
        }, "visible colors keep their original RGB values on all five bars")
    }
    let dim = NSColor(srgbRed: 0.01, green: 0.03, blue: 0.08, alpha: 1)
    check(palette(dim, dim).allSatisfy {
        $0.blueComponent > 0.25 && $0.blueComponent > $0.greenComponent && $0.greenComponent > $0.redComponent
    }, "a very dim tint becomes visible without losing its hue")
    let empty = NSImage(size: NSSize(width: 40, height: 40), flipped: false) { _ in true }
    check(BlurredArtwork.make(from: empty) == nil, "transparent artwork uses the existing fallback")
    let warm = palette(.red, .orange), flipped = palette(.orange, .red)
    check(warm[2].redComponent > warm[2].blueComponent, "a warm cover stays warm")
    check(warm[0].greenComponent < warm[4].greenComponent && flipped[0].greenComponent > flipped[4].greenComponent,
          "the gradient follows the positions of the artwork accents")
}

// MARK: - Codex hooks and concurrent turns

do {
    func event(_ name: String, turn: String = "turn-private") -> CodexEvent? {
        let input = #"{"hook_event_name":"\#(name)","turn_id":"\#(turn)","session_id":"session-private","prompt":"secret"}"#
        return CodexEvent.parse(Data(input.utf8))
    }
    let start = event("UserPromptSubmit")!
    check(!start.message.contains("private") && !start.message.contains("secret"), "only the opaque key leaves the relay")
    check(CodexEvent.decode(start.message) == start, "relay round trip")
    check(CodexEvent.decode("Stop:bad") == nil && event("Other") == nil && event("Stop", turn: "") == nil,
          "malformed and unrelated messages ignored")
    let monitor = CodexMonitor()
    var permissions = 0, finished = 0
    monitor.onFinish = { finished += 1 }
    monitor.onPermission = { permissions += 1 }
    monitor.receive(start)
    monitor.receive(start)
    monitor.receive(event("UserPromptSubmit", turn: "other")!)
    monitor.receive(event("PermissionRequest")!)
    monitor.receive(event("PermissionRequest")!)
    monitor.receive(event("PostToolUse", turn: "other")!)
    check(monitor.status == CodexStatus(count: 2, needsPermission: true) && permissions == 1, "waiting turn survives unrelated progress")
    monitor.receive(event("PostToolUse")!)
    check(monitor.status?.needsPermission == false, "tool completed")
    monitor.receive(event("Stop", turn: "other")!)
    check(finished == 1 && monitor.status?.count == 1, "announce each finish while retaining other turns")
    monitor.receive(event("Stop")!)
    monitor.receive(event("Stop")!)
    monitor.receive(event("PostToolUse")!)
    check(finished == 2 && monitor.status == nil, "finish once, late progress ignored")
    monitor.receive(start)
    monitor.receive(event("Interrupt")!)
    monitor.receive(event("Stop")!)
    check(finished == 2 && monitor.status == nil, "interrupt is silent even if a stop follows")
    monitor.receive(start)
    monitor.expire(at: Date().addingTimeInterval(3601))
    check(finished == 2 && monitor.status == nil, "missing stop expires silently")
    monitor.receive(event("Stop")!)
    check(finished == 3, "a late stop is still delivered after activity expiry")
    let restarted = CodexMonitor()
    var notices = 0
    restarted.onFinish = { notices += 1 }
    restarted.receive(event("Stop")!)
    restarted.receive(event("Stop")!)
    check(notices == 1 && restarted.status == nil, "stop without a start after restart is announced exactly once")
    restarted.receive(event("PostToolUse", turn: "resumed")!)
    check(restarted.status?.count == 1, "a tool event restores activity after restart")
    monitor.receive(start)
    monitor.setEnabled(false)
    check(monitor.status == nil, "disable resets all state")
}

// MARK: - The shared file shelf holds references and only releases a completed copy

do {
    let shelf = FileShelf()
    let one = URL(fileURLWithPath: "/tmp/Music one.mp3", isDirectory: false)
    let two = URL(fileURLWithPath: "/tmp/Музыка", isDirectory: true)
    let web = URL(string: "https://example.org/file")!
    check(!shelf.add([web]) && !shelf.add([]), "ignore non-file URLs and empty drops")
    check(shelf.add([one, two, one]) && shelf.files == [one, two] && shelf.current == one,
          "multiple files keep their order and deduplicate")
    shelf.step(-1)
    check(shelf.current == two, "previous wraps around")
    shelf.step(1)
    check(shelf.current == one, "next wraps around")
    shelf.finishDrag([one], operation: [])
    check(shelf.current == one, "a cancelled drag keeps its reference")
    shelf.finishDrag([one], operation: .copy)
    check(shelf.files == [two] && shelf.current == two, "a completed copy releases the dragged reference")
    shelf.add([two, one])
    shelf.finishDrag(shelf.files, operation: .copy)
    check(shelf.current == nil && shelf.files.isEmpty, "dragging the stack out clears its references")

    let model = IslandModel(settings: .shared, media: NowPlaying(), power: PowerMonitor(),
                            timer: CountdownTimer(), downloads: DownloadMonitor(), codex: CodexMonitor(),
                            meter: AudioMeter(), shelf: shelf)
    model.isVirtual = true
    model.notch = CGSize(width: 187, height: 27)
    model.scale = 1.4
    let emptyHeight = model.expandedHeight
    model.targetFiles(true)
    check(model.presentation == .fileDrop && model.visibility == 1, "a drag reveals a hidden virtual island")
    model.targetFiles(false)
    check(model.presentation == .idle && !model.isExpanded, "leaving a drop restores the resting island")
    model.pointerEntered()
    model.targetFiles(true)
    model.targetFiles(false)
    spin(0.35)
    check(model.isExpanded, "a cancelled drag re-arms normal hover")
    check(!model.containsFileDrop(CGPoint(x: 0, y: model.expandedHeight + 4)), "the hover margin cannot take a file")
    model.pointerExited()
    model.collapse()
    model.targetFiles(true)
    model.show(.updating(percent: 1))
    check(!model.isFileTarget && !model.receiveFiles([one]) && shelf.files.isEmpty, "a drop cannot hide installation")
    model.installationFailed()
    model.setShown(false)
    check(!model.receiveFiles([one]), "a hidden display cannot take files")
    model.setShown(true)
    model.targetFiles(true)
    check(model.receiveFiles([one, two]) && model.isExpanded && model.expandedHeight == emptyHeight + ShelfPanel.height,
          "dropping reveals exactly one shelf row")
    model.collapse()
    check(model.primaryActivity == .shelf, "files stay available when collapsed")
    model.timer.start(minutes: 2)
    let width = model.layout.width
    let gap = width / 2 + IslandModel.bubbleGap / 2
    check(!model.containsFileDrop(CGPoint(x: gap, y: 14)), "space beside a bubble cannot take files")
    let center = width / 2 + IslandModel.bubbleGap + model.bubbleSize / 2
    check(model.containsFileDrop(CGPoint(x: center, y: 14)), "the visible bubble accepts a file")
    model.pointerEntered()
    let location = CGPoint(x: 2900, y: 1250)
    model.pointer(at: location, overBubble: true)
    check(model.bubble == .shelf && model.layout.width == width, "entering the bubble does not move its hit target")
    model.swapActivities()
    model.pointer(at: location, overBubble: false)
    spin(0.35)
    check(!model.isExpanded && model.primaryActivity == .shelf, "swapping under a still cursor does not expand")
    model.pointerExited()
    shelf.remove([one,two])
    model.timer.cancel()
    spin(0.02)
    check(model.presentation == .idle && ActivityChoice.shared.promoted == nil, "empty shelf releases the activity")
}

// MARK: - Actual island model, including a hover already in flight

do {
    let codex = CodexMonitor()
    let model = IslandModel(settings: .shared, media: NowPlaying(), power: PowerMonitor(),
                            timer: CountdownTimer(), downloads: DownloadMonitor(), codex: codex, meter: AudioMeter())
    codex.onFinish = { [weak model] in model?.show(.codexDone) }
    let height = model.expandedHeight
    codex.receive(CodexEvent(kind: .start, key: "one"))
    check(model.primaryActivity == .codex && model.expandedHeight == height + CodexPanel.height, "compact and expanded Codex")
    codex.receive(CodexEvent(kind: .stop, key: "parallel"))
    check(model.showsCodexPanel && model.codexPanelStatus == nil && codex.status?.count == 1,
          "expanded island announces the other chat's completion")
    model.swipe(.up)
    check(model.codexPanelStatus?.count == 1, "live activity returns after dismissal")
    model.timer.start(minutes: 2)
    check(model.primaryActivity == .timer && model.bubble == .codex, "timer stays in front")
    model.downloads.preview(DownloadState(count: 1, percent: 50, name: "a"))
    check(model.bubble == .download, "normal activity order")
    codex.receive(CodexEvent(kind: .permission, key: "one"))
    check(model.bubble == .codex, "waiting request stays visible with two other activities")
    model.show(.codexPermission)
    codex.receive(CodexEvent(kind: .progress, key: "one"))
    check(model.alert == nil && model.bubble == .download, "progress restores activity order")
    model.timer.cancel()
    model.downloads.preview(nil)
    model.pointerEntered()
    model.show(.updating(percent: 30))
    spin(0.4)
    check(!model.isExpanded, "install cancels pending hover")
    model.pointerExited()
    model.pointerEntered()
    model.gestureEnded()
    spin(0.4)
    check(!model.isExpanded, "hover and re-armed hover cannot cover installation")
    model.tapped()
    model.swipe(.down)
    check(!model.isExpanded, "tap and swipe cannot cover installation")
    model.show(.codexDone)
    check(model.alert?.kind == .updating(percent: 30), "Codex cannot displace installation")
    check(model.alert?.duration == nil, "a slow install cannot time out")
    model.pointerExited()
    model.installationFailed()
    check(model.alert == nil, "a failed install releases the island")
    model.pointerEntered()
    spin(0.4)
    check(model.isExpanded, "normal hover still works after failure")
    model.beginInteraction()
    model.pointerExited()
    spin(0.4)
    check(model.isExpanded, "audio menu or drag can extend outside the panel")
    model.endInteraction()
    spin(0.4)
    check(!model.isExpanded, "leaving after interaction restores normal collapse")
    model.expand()
    model.show(.updating(percent: nil))
    check(!model.isExpanded, "install from expanded view becomes visible")
}

print(failures == 0 ? "All checks passed" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
