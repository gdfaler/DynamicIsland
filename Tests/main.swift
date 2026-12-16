// Regression checks without a test framework (Command Line Tools only): `scripts/test.sh`.
// Fakes stand in for the applications, so nothing is scripted and no permission is asked.

import AppKit
import JavaScriptCore
import CoreAudio
import Combine
import Accelerate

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
    var hint: PlaybackHint?
    var onChange: (() -> Void)?
    var artworkRequests = 0
    var seeks: [TimeInterval] = []
    init(_ id: String) { self.id = id }
    func set(_ new: Track?) { track = new; onChange?() }
    func start() {}
    func stop() {}
    func togglePlayPause() {}
    var skips = 0
    func next() { skips += 1 }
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

// MARK: - Delayed buffering UI, shared between displays and both player sizes

do {
    let source = FakeSource("browser")
    let media = NowPlaying(sources: [source])
    var waiting = song("video")
    waiting.isBuffering = true
    waiting.elementKey = "first"
    source.set(waiting)
    spin(0.12)
    check(media.bufferingStart == nil, "skip short playback stalls")
    var playing = waiting
    playing.isBuffering = false
    source.set(playing)
    spin(0.28)
    check(media.bufferingStart == nil, "stale delayed indicator is cancelled on resume")
    source.set(waiting)
    spin(0.18)
    waiting.elapsed += 0.1
    source.set(waiting)
    spin(0.24)
    let start = media.bufferingStart
    check(start != nil, "a continuing wait shows one indicator despite repeated media reports")
    waiting.stamp = Date()
    source.set(waiting)
    check(media.bufferingStart == start, "a new timestamp cannot restart the glint")
    waiting.elementKey = "another"
    source.set(waiting)
    check(media.bufferingStart == nil, "changing videos restarts the threshold")
    spin(0.40)
    check(media.bufferingStart != nil, "the new video has its own wait")
    media.togglePlayPause()
    check(media.bufferingStart == nil && media.track?.isPlaying == false, "pause hides both indicators immediately")
    source.set(waiting)
    source.set(nil)
    spin(0.42)
    check(media.bufferingStart == nil, "stopping the source cancels the pending indicator")
    for fraction in [0.0, 0.23, 0.88, 0.99, 1.0] {
        let mid = BufferingGlint.Span(width: 280, height: 5, fraction: fraction, elapsed: 0.75)
        let end = BufferingGlint.Span(width: 280, height: 5, fraction: fraction, elapsed: 1.4999)
        check(mid.start >= fraction * 280 && mid.start + mid.width == 280, "glint clip starts after the playhead")
        check(abs(mid.offset + mid.beam / 2 - mid.width / 2) < 0.001, "glint traverses the whole remaining track")
        check(end.offset >= end.width - 0.1 && end.beam <= end.width, "glint reaches the far end at every seek position")
    }
}

do {
    let model = IslandModel(settings: .shared, media: NowPlaying(sources: []), power: PowerMonitor(),
                            timer: CountdownTimer(), downloads: DownloadMonitor(), codex: CodexMonitor(), meter: AudioMeter())
    model.show(Snapshots.airPodsSample)
    let first = model.alert?.connectionStart
    let final = AirPods(symbol: "airpodspro", left: 92, right: 85, chargingCase: 55, main: nil)
    model.show(.airPods(name: "AirPods Pro", data: final))
    check(first != nil && model.alert?.connectionStart == first, "late charge levels do not replay the case entrance")
    model.show(.device(name: "Speakers", symbol: "hifispeaker"))
    check(model.alert?.connectionStart == nil, "a different device does not retain an AirPods entrance")
    let entering = PodMotion(elapsed: 0.45)
    check(entering.reveal(0) > entering.reveal(1) && entering.reveal(2) == 0, "earbuds and case enter in sequence")
    let finished = PodMotion.settled
    check(finished.exit == 1 && finished.spread == 1 && finished.reveal(2) == 1 && abs(finished.rise(2)) < 0.001,
          "reduced motion and the final frame show all real values in place")
}

// MARK: - AirPods reports and connection ordering

do {
    let output = AudioMonitor.Output(id: 7, uid: "A0-B1-C2-33-44-55:output", name: "Pods",
                                     symbol: "headphones", isBluetooth: true)
    let opaque = AudioMonitor.Output(id: 8, uid: "opaque", name: "Pods", symbol: "headphones", isBluetooth: true)
    typealias Device = [String: Any]
    func report(_ devices: [Device]) -> Data {
        let connected = devices.map { ["Pods": $0] }
        return try! JSONSerialization.data(withJSONObject: ["SPBluetoothDataType": [
            ["device_connected": connected, "device_not_connected": [["Pods": ["device_batteryLevelCase": "1%"]]]]
        ]])
    }
    var record: Device = ["device_address": "a0:b1:c2:33:44:55", "device_vendorID": "0x004C",
                          "device_productID": "0x2024", "device_batteryLevelLeft": " 92 %", "device_batteryLevelRight": 85,
                          "device_batteryLevelCase": "18%"]
    var other = record
    other["device_address"] = "00:11:22:33:44:55"
    other["device_batteryLevelLeft"] = "1%"
    let pair = AirPods(symbol: "airpodspro", left: 92, right: 85, chargingCase: 18, main: nil)
    check(AirPods.read(report([other, record]), for: output) == pair, "renamed AirPods, match Bluetooth UID")
    check(AirPods.read(report([other]), for: output) == nil, "same name, different address")
    check(AirPods.read(report([record, other]), for: opaque) == nil, "ambiguous name, no battery guess")
    check(AirPods.read(report([record]), for: opaque) == pair, "opaque ID with unique name")
    check(AirPods.read(report([]), for: output) == nil && AirPods.read(Data(), for: output) == nil,
          "disconnected or unreadable device report")
    record["device_vendorID"] = "0x0094"
    check(AirPods.read(report([record]), for: output) == nil, "different Bluetooth vendor")
    record["device_vendorID"] = "0x004c"
    record["device_batteryLevelCase"] = 255
    record["device_batteryLevelLeft"] = "0%"
    record["device_batteryLevelRight"] = true
    let partial = AirPods(symbol: "airpodspro", left: 0, right: nil, chargingCase: nil, main: nil)
    check(AirPods.read(report([record]), for: output) == partial, "preserve zero but omit unavailable charge")
    record["device_productID"] = "0x200A"
    record["device_batteryLevelLeft"] = nil
    record["device_batteryLevelMain"] = "100%"
    let max = AirPods(symbol: "airpodsmax", left: nil, right: nil, chargingCase: nil, main: 100)
    check(AirPods.read(report([record]), for: output) == max && !max.needsRefresh, "AirPods Max single battery")
    let expected = IslandAlert.Kind.airPods(name: "Pods", data: pair)
    let monitor = AirPodsMonitor { _ in pair }
    var events: [IslandAlert.Kind] = []
    monitor.onAlert = { events.append($0) }
    monitor.devicesChanged([output], initial: true)
    monitor.devicesChanged([output])
    spin(0.32)
    check(events.isEmpty, "no connection banner at startup or unrelated route changes")
    monitor.devicesChanged([])
    monitor.devicesChanged([output])
    monitor.selected(output)
    spin(0.4)
    monitor.selected(output)
    check(events == [expected], "connection and selection coalesce")
    monitor.devicesChanged([])
    monitor.selected(output)
    monitor.devicesChanged([output])
    spin(0.4)
    check(events == [expected, expected], "reconnect, default changed first")
    monitor.devicesChanged([])
    monitor.devicesChanged([output])
    monitor.devicesChanged([])
    spin(0.32)
    check(events.count == 2, "ignore disconnected pair")
    monitor.devicesChanged([output])
    monitor.enabled = false
    monitor.selected(output)
    spin(0.32)
    check(events.count == 2, "device notifications disabled mid-lookup")
    func delayedMonitor() -> AirPodsMonitor {
        var first = true
        return AirPodsMonitor { _ in
            defer { first = false }
            return first ? partial : AirPods(symbol: "airpodspro", left: nil, right: 85, chargingCase: 18, main: nil)
        }
    }
    let delayed = delayedMonitor(), interrupted = delayedMonitor(), dismissed = delayedMonitor()
    var current: IslandAlert.Kind?, otherAlert: IslandAlert.Kind?, closed: IslandAlert.Kind?
    delayed.currentAlert = { current }
    delayed.onAlert = { current = $0 }
    interrupted.currentAlert = { otherAlert }
    interrupted.onAlert = { otherAlert = $0 }
    dismissed.currentAlert = { closed }
    dismissed.onAlert = { closed = $0 }
    for item in [delayed, interrupted, dismissed] { item.devicesChanged([output]) }
    spin(0.4)
    check(current == .airPods(name: "Pods", data: partial) && current == otherAlert && current == closed,
          "connection alone, incomplete data")
    otherAlert = .timerDone
    closed = nil
    spin(0.95)
    let complete = AirPods(symbol: "airpodspro", left: 0, right: 85, chargingCase: 18, main: nil)
    check(current == .airPods(name: "Pods", data: complete), "case arrives later without losing the other earbud")
    check(otherAlert == .timerDone && closed == nil, "late AirPods data cannot overwrite or revive another alert")
    let ordinary = AirPodsMonitor { _ in nil }
    ordinary.onAlert = { events.append($0) }
    ordinary.selected(opaque)
    spin(0.4)
    check(events.last == .device(name: "Pods", symbol: "headphones"), "ordinary Bluetooth selection fallback")
    let named = AudioMonitor.Output(id: 11, uid: "buds", name: "AirPods", symbol: "airpods", isBluetooth: true)
    ordinary.selected(named)
    spin(0.4)
    let unknown = AirPods(symbol: "airpods", left: nil, right: nil, chargingCase: nil, main: nil)
    check(events.last == .airPods(name: "AirPods", data: unknown), "no readings still animates without fake charge")
    ordinary.enabled = false
    check(IslandAlert(kind: expected).earWidth * 2 + 187 + 24 <= 560, "battery banner fits a drag target")
}

// MARK: - Player routing, display profiles and visualizer demand

do {
    let remote = MediaRemoteSource()
    let media = NowPlaying(sources: [remote])
    func send(_ bundle: String) {
        let payload: [String: Any] = ["bundle": bundle, "title": "Same track", "playing": true]
        remote.handle(try! JSONSerialization.data(withJSONObject: payload))
    }
    send("local.first")
    let first = remote.id
    check(media.pinPlayer(first), "identified system app can be pinned")
    send("local.second")
    check(!media.pinActive && media.pinnedID == first && media.playbackID?.source != first
          && !media.pinPlayer(first), "another owner of the system session cannot inherit a pin")
    send("")
    check(!media.pinActive && media.playerIDs.isEmpty && !media.pinPlayer(remote.id),
          "anonymous system sessions remain automatic")
    send("local.first")
    check(media.pinActive, "system app regains its own pin")
}

do {
    let suite = "island-tests." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let a = FakeSource("local"), b = FakeSource("browser")
    var images: [(NSImage?) -> Void] = []
    let media = NowPlaying(sources: [a, b], preferences: prefs) { _, apply in images.append(apply) }
    a.set(song("song", art: "https://x/1"))
    images.first?(NSImage(size: NSSize(width: 4, height: 4)))
    b.set(song("video", art: "https://x/2"))
    check(media.activeName == a.id && media.playerIDs == [a.id, b.id], "automatic selection is sticky")
    media.seek(to: 51)
    media.pinPlayer(a.id)
    b.set(song("video", art: "https://x/2", playing: false))
    check(media.track?.elapsed == 51, "pinning the current player preserves an in-flight seek")
    check(media.pinPlayer(b.id) && media.pinActive && media.isLive && media.artwork == nil,
          "a paused player can be selected without showing the last app's artwork")
    media.seek(to: 123)
    a.set(song("next"))
    check(b.seeks == [123] && a.seeks == [51] && media.track?.elapsed == 123, "controls follow the pin")
    b.set(nil)
    check(media.activeName == a.id && media.pinnedID == b.id && !media.pinActive,
          "missing pin falls back to an available app")
    check(!media.pinPlayer(b.id) && !media.cyclePlayer(forward: true), "unavailable player cannot be selected")
    b.set(song("returned", playing: false))
    check(media.activeName == b.id && media.pinActive, "pin returns with the app")
    let restored = NowPlaying(sources: [FakeSource(a.id), FakeSource(b.id)], preferences: prefs)
    check(restored.pinnedID == b.id, "pin persists across launches")
    let settings = Settings(defaults: prefs)
    settings.fileShelf = true
    settings.expandOnHover = true
    let timer = CountdownTimer(), downloads = DownloadMonitor(), codex = CodexMonitor()
    func display(_ id: String) -> IslandModel {
        let model = IslandModel(settings: settings, media: media, power: PowerMonitor(), timer: timer,
                                downloads: downloads, codex: codex, meter: AudioMeter())
        model.configureDisplay(id)
        return model
    }
    let main = display("main"), external = display("external")
    check(main.isPlayerTarget(CGPoint(x: -100, y: 15)) && !main.isPlayerTarget(CGPoint(x: 100, y: 15)),
          "only artwork swipes switch players in compact mode")
    main.swipe(.left, overPlayer: true)
    check(media.activeName == a.id && media.pinActive, "forward swipe wraps and pins")
    main.swipe(.left)
    check(a.skips == 1 && b.skips == 0, "regular swipe still skips tracks")
    b.set(nil)
    main.swipe(.left, overPlayer: true)
    check(a.skips == 1, "closing the other player during a swipe cannot cause a skip")
    b.set(song("returned", playing: false))
    main.swipe(.right, overPlayer: true)
    check(media.activeName == b.id && media.pinActive, "reverse swipe wraps")
    media.pinPlayer(nil)
    check(media.activeName == a.id && NowPlaying(sources: [FakeSource(b.id)], preferences: prefs).pinnedID == nil,
          "automatic selection unpins and returns to playing audio")

    let profile = DisplayProfile(scale: 1.75, style: .pill, hover: false, fullscreen: true,
                                 hidden: [.music, .shelf, .codex, .download])
    settings.setProfile(profile, for: "external")
    external.isVirtual = true
    external.configureDisplay("external")
    check(Settings(defaults: prefs).profiles["external"] == profile && main.profile == DisplayProfile(),
          "profiles persist per monitor")
    check(profile.scaleFactor(notched: false, global: 1, automatic: 2) == 1.75
          && main.profile.scaleFactor(notched: true, global: 2, automatic: 2) == 1
          && profile.scaleFactor(notched: true, global: 2, automatic: 2) == 1.5, "display scales are independent and bounded")
    check(!external.canReceiveFiles && main.canReceiveFiles && main.showsMusic && !external.showsMusic,
          "local overrides also apply to file drops and the expanded player")
    timer.start(minutes: 2)
    downloads.preview(DownloadState(count: 1, percent: 20, name: "test"))
    codex.showPermissionRequests = true
    codex.receive(CodexEvent(kind: .permission, key: "test"))
    external.show(.codexPermission)
    external.show(.downloaded(name: "test"))
    check(external.alert == nil && external.primaryActivity == .timer && external.bubble == nil
          && !external.showsCodexPanel && !external.showsDownloads, "hidden activities stay out of panels and alerts")
    check(main.primaryActivity == .music && main.bubble == .codex && main.showsDownloads,
          "other display still shows urgent activity")
    ActivityChoice.shared.promoted = .music
    external.pointerEntered()
    spin(0.34)
    check(!external.isExpanded && ActivityChoice.shared.promoted == .music, "local hover and shared selection")
    external.pointerExited()
    ActivityChoice.shared.promoted = nil
    timer.cancel()
    downloads.preview(nil)
    external.show(.timerDone)
    check(external.alert != nil, "enabled alert appears")
    settings.setProfile(DisplayProfile(hidden: [.timer]), for: "external")
    external.configureDisplay("external")
    check(external.alert == nil && external.showsMusic, "changing a filter dismisses an existing excluded alert")
    settings.setProfile(DisplayProfile(), for: "external")
    check(Settings(defaults: prefs).profiles.isEmpty && external.canReceiveFiles, "reset restores defaults")
}

do {
    let meter = AudioMeter()
    let first = NSObject(), second = NSObject()
    let a = ObjectIdentifier(first), b = ObjectIdentifier(second)
    meter.setBarsVisible(true, for: a)
    meter.setBarsVisible(true, for: b)
    meter.setBarsVisible(false, for: a)
    spin(0.03)
    check(meter.hasVisibleBars, "one display keeps audio analysis alive")
    meter.setBarsVisible(false, for: b)
    spin(0.05)
    check(meter.hasVisibleBars, "short layout transitions keep the same audio input")
    meter.setBarsVisible(true, for: a)
    spin(0.9)
    check(meter.hasVisibleBars, "a new visible view cancels pending shutdown")
    meter.setBarsVisible(false, for: a)
    spin(0.95)
    check(!meter.hasVisibleBars, "hidden bars release the audio input")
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
    let now = Date()
    for code in [kAudioDevicePermissionsError, kAudioHardwareIllegalOperationError] {
        var retry = CaptureRetry()
        check(retry.failed(code, at: now) == nil, "no retry after a refusal \(code)")
        check(!retry.allows(at: now.addingTimeInterval(3600)), "stays off \(code)")
        retry.select([22])
        check(!retry.allows(at: now), "player change cannot bypass a refusal")
        retry.reset()
        check(retry.allows(at: now), "a fresh request is allowed again")
    }
    var retry = CaptureRetry()
    retry.select([11])
    _ = retry.failed(kAudioDeviceUnsupportedFormatError, at: now)
    retry.select([11])
    check(!retry.allows(at: now), "same unsupported process stays stopped")
    retry.select([22])
    check(retry.allows(at: now), "a different process may have a supported format")
    let delays = (0..<8).map { _ in retry.failed(kAudioHardwareNotReadyError, at: now) ?? -1 }
    check(delays == [1, 2, 4, 8, 16, 32, 60, 60], "the pause grows and is capped")
    check(!retry.allows(at: now.addingTimeInterval(59)) && retry.allows(at: now.addingTimeInterval(60)), "waits it out")
    retry.started(at: now)
    check(retry.failed(kAudioHardwareNotReadyError, at: now.addingTimeInterval(31)) == 1, "a healthy run resets the pause")
}

// MARK: - Audio-only visualizer (no tap is started and no permissions are requested)

private func feed(_ samples: TapSamples, _ left: [Float], channels: UInt32 = 1, right: [Float]? = nil) {
    let list = AudioBufferList.allocate(maximumBuffers: 2)
    defer { free(list.unsafeMutablePointer) }
    left.withUnsafeBytes { a in
        (right ?? []).withUnsafeBytes { b in
            list.unsafeMutablePointer.pointee.mNumberBuffers = right == nil ? 1 : 2
            list[0] = AudioBuffer(mNumberChannels: channels, mDataByteSize: UInt32(a.count),
                                  mData: UnsafeMutableRawPointer(mutating: a.baseAddress))
            if right != nil {
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(b.count),
                                      mData: UnsafeMutableRawPointer(mutating: b.baseAddress))
            }
            samples.receive(UnsafePointer(list.unsafeMutablePointer))
        }
    }
}

do {
    let samples = TapSamples()
    var window = [Float](repeating: 0, count: TapSamples.count)
    let half = window.count / 2
    feed(samples, [Float](repeating: 1, count: half))
    check(!samples.copyWindow(into: &window), "wait for a full audio window")
    feed(samples, [Float](repeating: -1, count: half + 6), right: [Float](repeating: 0, count: half))
    check(samples.copyWindow(into: &window) && window[half-1] == 1 && window[half] == -0.5,
          "split stereo uses the shorter input and averages both channels")
    check(!samples.copyWindow(into: &window), "a frame is consumed only once")
    feed(samples, [0.25, 0.75, -0.5, 0.25], channels: 2)
    check(samples.copyWindow(into: &window) && window.suffix(2) == [0.5, -0.125] && window.first == 1,
          "interleaved stereo is mixed in chronological order across the ring boundary")
    let long = (0..<(window.count + 37)).map(Float.init)
    feed(samples, long)
    check(samples.copyWindow(into: &window) && window.elementsEqual(long.suffix(window.count)),
          "an oversized audio callback keeps only the latest window")
    feed(samples, [.nan, .infinity])
    check(samples.copyWindow(into: &window) && window.suffix(2) == [0,0], "invalid values cannot poison the FFT")

    let n = TapSamples.count
    var hann = [Float](repeating: 0, count: n)
    vDSP_hann_window(&hann, vDSP_Length(n), Int32(vDSP_HANN_NORM))
    let fft = vDSP_create_fftsetup(vDSP_Length(log2(Float(n))), FFTRadix(kFFTRadix2))!
    defer { vDSP_destroy_fftsetup(fft) }
    for rate: Float in [44100, 48000] {
        for (band, hz) in [92, 300, 950, 3000, 8000].enumerated() {
            let signal = (0..<n).map { sinf(Float($0) * 2 * .pi * Float(hz) / rate) * 0.08 }
            let result = AudioMeter.spectrum(signal, sampleRate: rate, fft: fft, hann: hann)
            check(result.firstIndex(of: result.max()!) == band, "band \(band) at \(rate) Hz")
        }
    }
}

if #available(macOS 14.2, *) {
    check(SystemAudioTap.description(including: []) == nil &&
          SystemAudioTap.description(including: [0, 42]) == nil, "never create an ambiguous tap")
    let tap = SystemAudioTap.description(including: [42, 61])!
    check(tap.isPrivate && !tap.isExclusive && tap.muteBehavior == .unmuted && tap.processes == [42, 61],
          "only the specified player processes feed the tap, leaving playback alone")
    let safari = "com.apple.Safari", webKit = "com.apple.WebKit.GPU"
    func webKitOwner(_ name: String?, _ player: String = "com.apple.Safari") -> Bool {
        PlayerAudioProcesses.ownsHelper(player: player, bundle: webKit, name: name, executable: nil, playerURL: nil)
    }
    check(webKitOwner("Safari Graphics and Media") && webKitOwner("Графика и медиафайлы (Safari)") &&
          !webKitOwner(nil) && !webKitOwner("Other Graphics and Media") &&
          !webKitOwner("Safari Technology Preview Graphics and Media") &&
          !webKitOwner("Safari Graphics and Media", "com.apple.Music"), "never tap WebKit as a group")
    let chrome = "com.google.Chrome", root = URL(fileURLWithPath: "/Applications/Google Chrome.app")
    func isChrome(_ name: String, _ path: String) -> Bool {
        PlayerAudioProcesses.ownsHelper(player: chrome, bundle: name, name: nil,
                                        executable: URL(fileURLWithPath: path), playerURL: root)
    }
    let executable = root.path + "/Contents/Frameworks/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
    check(isChrome(chrome + ".helper", executable) && !isChrome("unrelated", executable) &&
          !isChrome(chrome + ".helper", root.path + ".other/Contents/Browser"),
          "browser helper also has to live inside the selected browser")
    check(NowPlaying.audioPlayer(for: MediaRemoteSource.prefix + safari) == safari &&
          NowPlaying.audioPlayer(for: "com.spotify.client") == "com.spotify.client" &&
          NowPlaying.audioPlayer(for: MediaRemoteSource.prefix + "ru.keepcoder.Telegram") == nil &&
          NowPlaying.audioPlayer(for: webKit) == nil, "unknown or shared sources stay animation-only")
    let graph = SystemAudioTap.composition(for: tap)
    let sources = graph[kAudioAggregateDeviceTapListKey] as? [[String: Any]]
    check(graph[kAudioAggregateDeviceIsPrivateKey] as? Bool == true && graph[kAudioAggregateDeviceSubDeviceListKey] == nil &&
          sources?.count == 1 && sources?.first?[kAudioSubTapUIDKey] as? String == tap.uuid.uuidString,
          "only the process tap feeds the private device")
}

private final class SimulatedTap: AudioTapInput {
    let startAction: (TapSamples) throws -> Void
    let stopAction: () -> Void
    init(start: @escaping (TapSamples) throws -> Void, stop: @escaping () -> Void) {
        startAction = start
        stopAction = stop
    }
    func start(into samples: TapSamples, isCurrent: () -> Bool) throws -> Float {
        guard isCurrent() else { throw CancellationError() }
        try startAction(samples)
        return 44100
    }
    func stop() { stopAction() }
}

// Native players can miss the pause notification while changing sources.
do {
    let runner = DeferredScripts()
    let spotify = ScriptablePlayer(.spotify, runner: runner, isRunning: { true })
    let browserRunner = DeferredScripts()
    let safari = BrowserSource(.safari, runner: browserRunner, isRunning: { true })
    let media = NowPlaying(sources: [spotify, safari])
    let suite = "island-handoff-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = Settings(defaults: defaults)
    settings.reactiveViz = true
    settings.captureIfNeeded = true
    let started = DispatchSemaphore(value: 0), stopped = DispatchSemaphore(value: 0)
    let meter = AudioMeter { _ in
        SimulatedTap(start: { _ in started.signal() }, stop: { stopped.signal() })
    }
    let levels = DeferredScripts()
    var resolved = [String]()
    let router = VisualizerRouter(media, meter, settings, runner: levels, resolve: { id in
        resolved.append(id)
        return Just([AudioObjectID(11)]).eraseToAnyPublisher()
    })
    defer {
        spotify.setRunning(false)
        safari.setRunning(false)
        withExtendedLifetime(router) {}
        WebSpectrum.enabled = nil
    }
    func local(_ playing: Bool) -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        let values: [NSAppleEventDescriptor] = [.init(string: "song"), .init(string: "artist"), .init(string: ""),
            .init(int32: 140000), .init(int32: 33), .init(boolean: playing), .init(string: "spotify:track:test"), .init(string: "")]
        for (i, field) in values.enumerated() { list.insert(field, at: i + 1) }
        return list
    }
    meter.setBarsVisible(true, for: ObjectIdentifier(media))
    spotify.setRunning(true)
    runner.reads[0](local(true), nil)
    spin(0.05)
    check(started.wait(timeout: .now() + 1) == .success && media.audioPlayerID == spotify.id, "Spotify initially selected")
    safari.setRunning(true)
    browserRunner.answer(0, playing: true)
    check(runner.reads.count == 2 && runner.readScripts.last?.contains("if currentState is playing then return {true}") == true,
          "a competing Safari playback immediately checks Spotify")
    spotify.verifyPlayback()
    check(runner.reads.count == 2, "no overlapping checks")
    if runner.reads.count == 2 { runner.reads[1](local(false), nil) }
    check(media.audioPlayerID == safari.id && media.webAddress?.key == "player7",
          "a missed native pause hands off to the actual Safari element")
    check(stopped.wait(timeout: .now() + 1) == .success, "the old Spotify input is released")
    spin(0.05)
    levels.reads.first?(NSAppleEventDescriptor(string: "[[10,20,25,30,35],[40,50,60,70,75]]"), nil)
    check(meter.isReactive && resolved == [spotify.id], "direct Safari levels replace the tap without browser capture")
    spotify.verifyPlayback()
    check(runner.reads.count == 2, "paused player performs no watchdog reads")
}

do {
    let script = DeferredScripts()
    let native = ScriptablePlayer(.spotify, runner: script, isRunning: {true})
    native.setRunning(true)
    let fields = NSAppleEventDescriptor.list()
    for (i,field) in [NSAppleEventDescriptor(string: "track"), .init(string: "artist"), .init(string: ""),
                      .init(int32: 100000), .init(int32: 18), .init(boolean: true)].enumerated() {
        fields.insert(field, at: i + 1)
    }
    script.reads[0](fields, nil)
    let stamp = native.track?.stamp
    spin(1.85)
    check(script.reads.count == 2, "the active native player checks itself even without a competing source")
    let same = NSAppleEventDescriptor.list()
    same.insert(NSAppleEventDescriptor(boolean: true), at: 1)
    script.reads.last?(same, nil)
    check(native.track?.stamp == stamp && native.track?.isPlaying == true, "a confirmed player keeps its reference time")
    native.verifyPlayback()
    native.togglePlayPause()
    script.reads.last?(NSAppleEventDescriptor.list(), nil)
    check(native.track?.isPlaying == true, "an older check cannot overwrite a newer control")
    native.setRunning(false)
}

do {
    let entered = DispatchSemaphore(value: 0), proceed = DispatchSemaphore(value: 0)
    let stale = DispatchSemaphore(value: 0), next = DispatchSemaphore(value: 0)
    let meter = AudioMeter { ids in
        if ids == [10] {
            entered.signal()
            _ = proceed.wait(timeout: .now() + 2)
        }
        return SimulatedTap(start: { _ in
            (ids == [10] ? stale : next).signal()
        }, stop: {})
    }
    meter.setProcesses([10])
    check(entered.wait(timeout: .now() + 1) == .success, "first player is being configured")
    meter.setProcesses([20])
    proceed.signal()
    check(next.wait(timeout: .now() + 1) == .success && stale.wait(timeout: .now()) == .timedOut,
          "a superseded player cannot start capture after the handoff")
    meter.setProcesses([])
}

do {
    let entered = DispatchSemaphore(value: 0), denied = DispatchSemaphore(value: 0)
    let proceed = DispatchSemaphore(value: 0), retried = DispatchSemaphore(value: 0)
    let meter = AudioMeter { ids in
        SimulatedTap(start: { _ in
            if ids == [10] {
                entered.signal()
                _ = proceed.wait(timeout: .now() + 2)
                throw TapFailure(status: kAudioDevicePermissionsError)
            }
            retried.signal()
        }, stop: { denied.signal() })
    }
    meter.setProcesses([10])
    check(entered.wait(timeout: .now() + 1) == .success, "first permission request in progress")
    meter.setProcesses([20])
    proceed.signal()
    check(denied.wait(timeout: .now() + 1) == .success && retried.wait(timeout: .now() + 0.15) == .timedOut,
          "an explicit denial survives a handoff during start")
    meter.setProcesses([])
}

do {
    let suite = "island-visualizer-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "reactiveViz")
    defaults.set("unsupported", forKey: "appLanguage")
    let settings = Settings(defaults: defaults)
    check(!settings.reactiveViz, "legacy visualizer must not opt into system audio")
    check(settings.language == .system, "missing or unsupported language follows the system")
    settings.language = .ru
    check(Settings(defaults: defaults).language == .ru && AppLanguage.en.text("Settings…") == "Settings…",
          "language preference survives a new session, English uses the original text")
    check(!settings.codexPermissionAlerts, "manual Codex alerts are opt-in on upgrade")
    settings.codexPermissionAlerts = true
    check(Settings(defaults: defaults).codexPermissionAlerts, "manual Codex preference persists")
    let music = FakeSource("com.apple.Music"), spotify = FakeSource("com.spotify.client")
    let unknown = FakeSource("other")
    let media = NowPlaying(sources: [music, spotify, unknown])
    let started = DispatchSemaphore(value: 0), stopped = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var sessions: [[AudioObjectID]] = []
    let meter = AudioMeter { ids in
        SimulatedTap(start: { _ in
            lock.lock()
            sessions.append(ids)
            lock.unlock()
            started.signal()
        }, stop: { stopped.signal() })
    }
    let playerAudio = CurrentValueSubject<[AudioObjectID], Never>([11])
    let spotifyAudio = CurrentValueSubject<[AudioObjectID], Never>([])
    var selections: [String] = []
    let watch = VisualizerRouter(media, meter, settings, resolve: { source in
        selections.append(source)
        return (source == music.id ? playerAudio : spotifyAudio).eraseToAnyPublisher()
    })
    defer { withExtendedLifetime(watch) {}; WebSpectrum.enabled = nil }
    func didStart() -> Bool { started.wait(timeout: .now() + 1) == .success }
    func didStop() -> Bool { stopped.wait(timeout: .now() + 1) == .success }
    func noStart() -> Bool { started.wait(timeout: .now() + 0.10) == .timedOut }
    let shared = song("Same track")
    music.set(shared)
    meter.setBarsVisible(true, for: ObjectIdentifier(media))
    spin(0.07)
    meter.outputChanged()
    check(meter.hasVisibleBars && selections.isEmpty && noStart(), "no discovery or capture by default")
    settings.reactiveViz = true
    check(!settings.captureIfNeeded && selections.isEmpty && noStart(), "direct analysis alone never authorizes capture")
    settings.captureIfNeeded = true
    check(didStart() && Settings(defaults: defaults).captureIfNeeded, "explicit fallback starts only the chosen app")
    spotify.set(shared)
    playerAudio.send([11])
    check(noStart(), "a second player or unchanged audio list does not restart the tap")
    check(media.pinPlayer(spotify.id) && didStop() && noStart(), "handoff stops the old source even on the same song")
    playerAudio.send([13])
    check(noStart(), "stale player cannot supply data while Spotify is starting")
    spotifyAudio.send([22])
    check(didStart(), "a newly registered Spotify helper starts capture")
    spotifyAudio.send([23])
    check(didStop() && didStart(), "Spotify helper replacement restarts just its own tap")
    spotifyAudio.send([])
    meter.outputChanged()
    check(didStop() && noStart(), "a missing helper never starts a global tap")
    spotifyAudio.send([24])
    check(didStart(), "late registration restores the chosen browser")
    spotify.set(song("Paused", playing: false))
    spotifyAudio.send([25])
    check(didStop() && noStart(), "a paused player releases both the tap and the process observer")
    spotify.set(shared)
    check(didStart(), "resuming playback uses the latest helper")
    unknown.set(shared)
    check(media.pinPlayer(unknown.id) && didStop() && noStart(), "unsupported sources get animation only")
    check(media.pinPlayer(music.id) && didStart(), "switching back to Music selects its current process")
    settings.reactiveViz = false
    check(didStop(), "no capture releases the input while music continues")
    music.set(song("Next"))
    playerAudio.send([14])
    meter.outputChanged()
    check(noStart() && !Settings(defaults: defaults).reactiveViz, "a device or track change cannot re-enable audio")
    lock.lock()
    check(sessions == [[11], [22], [23], [24], [25], [13]], "audio inputs are scoped to the player on every change")
    lock.unlock()
    check(selections == [music.id, spotify.id, spotify.id, music.id], "only eligible active players are resolved")
}

do {
    let events = NSLock()
    var starts = 0, stops = 0
    var stream: TapSamples?
    let meter = AudioMeter { _ in
        SimulatedTap(start: { samples in
            events.lock()
            starts += 1
            let attempt = starts
            stream = samples
            events.unlock()
            if attempt == 1 { throw TapFailure(status: kAudioDevicePermissionsError) }
            feed(samples, [Float](repeating: 0, count: TapSamples.count))
            if attempt == 2 {
                feed(samples, [Float](repeating: 0.00001, count: TapSamples.count))
            }
        }, stop: { events.lock(); stops += 1; events.unlock() })
    }
    meter.setProcesses([42])
    spin(0.1)
    meter.setProcesses([])
    meter.setProcesses([42])
    spin(0.1)
    events.lock()
    check(starts == 1 && stops == 1 && !meter.isReactive, "a refusal never loops on pause or resume")
    events.unlock()
    meter.setProcesses([])
    meter.resetRetry()
    meter.setProcesses([42])
    meter.setProcesses([42])
    for _ in 0..<50 where !meter.isReactive { spin(0.02) }
    events.lock()
    let previous = stream
    events.unlock()
    let tone = (0..<TapSamples.count).map { sinf(Float($0) * 0.12) }
    if let previous { feed(previous, tone) }
    for _ in 0..<50 where !meter.read().contains(where: { $0 > 0 }) { spin(0.02) }
    check(meter.isReactive && meter.read().contains { $0 > 0 }, "a fresh request enables audio-driven bars")
    spin(0.62)
    check(!meter.isReactive, "no new frames returns to animation instead of freezing old levels")
    if let previous { feed(previous, tone) }
    spin(0.1)
    check(meter.isReactive, "a resumed stream becomes reactive again")
    meter.outputChanged()
    if let previous { feed(previous, tone) }
    spin(0.12)
    check(!meter.isReactive, "an output change drops old samples and starts cleanly on silent input")
    meter.setProcesses([])
    spin(0.08)
    events.lock()
    check(starts == 3 && stops == 3 && meter.read().allSatisfy { $0 == 0 }, "pause releases the input and the waveform")
    events.unlock()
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

// MARK: - Reaching menu bar controls from either side

do {
    var route = MenuBarApproach()
    func menu(_ x: CGFloat, _ y: CGFloat = 13, end: CGFloat = 130, pressed: Bool = false) -> Bool {
        route.update(at: CGPoint(x: x, y: y), barHeight: 32, notchEdge: 90,
                     outerEdge: end, buttonsDown: pressed)
    }
    check(!menu(110, 65) && !menu(110), "rising from below leaves the right shoulder interactive")
    check(!menu(94) && !menu(156) && !menu(155), "outward motion and small jitter do not clear the island")
    check(menu(150) && menu(120) && menu(94, pressed: true), "a leftward approach clears before the first click")
    check(menu(110, 35) && !menu(110, 44) && !menu(110), "slack at the bottom, then restore and re-arm from below")
    check(!menu(220) && menu(100) && !menu(76), "fast motion can cross the edge in a single event")
    check(!menu(230) && !menu(107, pressed: true) && !menu(107), "a file drag does not become a menu approach")
    check(!menu(260) && menu(208, end: 175) && menu(200, end: 100),
          "a collapsing bubble cannot restore content under a stationary pointer")
    check(!menu(250) && menu(124) && !menu(124, -2), "leaving the display clears the approach")
    check(!menu(250) && !menu(184) && !menu(184, end: 166) && !menu(185, end: 166),
          "a newly arriving bubble does not clear on stationary or outward motion")
    check(menu(180, end: 166) && !menu(180, 50), "moving back left reveals the wider island")
    check(!menu(185, 50) && !menu(155, 36) && !menu(105), "a diagonal from below is still normal hover")
    check(!menu(-110, 65) && !menu(-110) && !menu(-92), "rising from below on the left is also normal hover")
    check(!menu(-200) && !menu(-166) && menu(-165), "left approach starts within 36 points")
    check(!menu(125), "crossing the centre never transfers an active approach to the other side")
    check(!menu(-185) && !menu(-124, pressed: true) && !menu(-118), "left side keeps file drags")
    check(!menu(-190) && menu(-125) && !menu(-70), "fast left entry and centre exit")

    var previous: CGFloat = 0
    for distance in stride(from: 46, through: 0, by: -1) {
        let x = CGFloat(130 + distance)
        let a = MenuBarReveal(pointerX: x, edge: 130)
        let b = MenuBarReveal(pointerX: -x, edge: 130, bubbleSpan: 34)
        check(a.right == b.left && a.left == 0 && b.bubble == 0 && b.right == 0,
              "visual progress is symmetric and confined to the approached side")
        check(a.right >= previous && a.right - previous < 0.05, "no visual step at the threshold")
        if distance >= 36 { check(a.right == 0, "keep the full island until the nearer threshold") }
        if distance == 18 { check(a.right == 0.5, "halfway through the approach") }
        previous = a.right
    }
    check(previous == 1, "clear the entire shoulder by the original edge")
}

do {
    let prefs = Settings()
    let media = NowPlaying(sources: [])
    let timer = CountdownTimer()
    func display() -> IslandModel {
        IslandModel(settings: prefs, media: media, power: PowerMonitor(), timer: timer,
                    downloads: DownloadMonitor(), codex: CodexMonitor(), meter: AudioMeter())
    }
    let local = display(), remote = display()
    local.notch = CGSize(width: 180, height: 32)
    remote.notch = CGSize(width: 160, height: 28)
    remote.isVirtual = true
    remote.scale = 1.5
    media.present(song("Player"))
    func move(_ m: IslandModel, _ x: CGFloat, _ y: CGFloat = 15) -> Bool {
        m.routeToMenu(at: CGPoint(x: x, y: y), barHeight: 32, buttonsDown: false)
    }
    check(!move(local, 250) && !move(local, 186), "outside the compact approach range")
    timer.start(minutes: 2)
    check(local.bubble == .timer && move(local, 182), "the range grows with the bubble")
    let box = local.layout
    let first = local.menuReveal(for: box)
    check(first.bubble > 0 && first.bubble < 1 && first.right == 0 && first.left == 0,
          "the detached bubble yields before the visualizer")
    check(move(local, 144), "approach continues after passing the bubble")
    let half = local.menuReveal(for: box)
    check(half.right == 0.5 && half.bubble == 1 && half.left == 0, "right shoulder yields separately")
    check(move(local, 150) && local.menuReveal(for: box).right < half.right, "reversing restores proportionally")
    check(move(local, 120), "inside the original island")
    let right = box.menuInsets(local.menuReveal(for: box), notchWidth: local.notch.width)
    check(right.offset + right.width / 2 == local.notch.width / 2 && right.offset - right.width / 2 == -box.width / 2,
          "right access ends at the camera and keeps the left edge fixed")
    check(!remote.exposesMenuBar && remote.menuReveal(for: remote.layout) == MenuBarReveal(),
          "the other screen keeps its full width")
    check(!move(local, -240) && !move(local, -165) && move(local, -144), "no extra bubble reach on the left")
    let leftHalf = local.menuReveal(for: box)
    check(leftHalf.left == 0.5 && leftHalf.right == 0 && leftHalf.bubble == 0, "left access leaves the bubble intact")
    check(move(local, -115), "inside the original left shoulder")
    let left = box.menuInsets(local.menuReveal(for: box), notchWidth: local.notch.width)
    check(left.offset - left.width / 2 == -local.notch.width / 2 && left.offset + left.width / 2 == box.width / 2,
          "left access ends at the camera and keeps the right edge fixed")
    check(move(local, -145) && local.menuReveal(for: box).left < 0.5 && !move(local, -170),
          "outward motion restores the left side")
    check(!move(local, 230) && move(local, 120), "re-enter from the right")
    check(!move(remote, 300) && move(remote, 248), "profile scale changes the approach edge")
    check(!move(remote, 240, 45), "the real menu bar height stays independent of island scaling")
    timer.cancel()
    check(move(local, 108) && local.bubble == nil, "removing a bubble keeps native clicks available")
    local.userExpand()
    check(!local.isExpanded, "a pending hover cannot cover the icons")
    local.show(.timerDone)
    check(local.exposesMenuBar && local.menuReveal(for: local.layout).right == 1, "alerts also yield")
    local.swipe(.up)
    local.setShown(false)
    check(!local.exposesMenuBar, "leaving a display clears menu access")
    local.setShown(true)
    check(!move(local, 110), "no stale entry on a newly shown display")
    local.pointerEntered()
    check(!move(local, 250) && move(local, 120), "approach cancels pending hover")
    spin(0.33)
    check(!local.isExpanded && !local.isHovering, "no late expansion under the menu")
    check(!move(local, 110, 60), "leaving the bar restores the island")
    local.pointerEntered()
    spin(0.34)
    check(local.isExpanded, "normal upward hover still opens the player")
    local.beginInteraction()
    check(!move(local, 300) && !move(local, 130) && local.isExpanded, "scrubbing and pickers stay open")
    local.endInteraction()
    check(!move(local, 300) && move(local, 205) && !local.isExpanded, "expanded player yields to menu navigation")
    check(move(local, 205) && !move(local, 45), "expanded reach holds until returning to the centre")
    local.gestureBegan()
    check(!move(local, 230) && !move(local, 115), "a trackpad gesture keeps control")
    local.gestureEnded()
    local.targetFiles(true)
    check(!move(local, 260) && !move(local, 105) && local.isFileTarget, "file drop remains available")
    local.targetFiles(false)
}

// MARK: - The bubble flows into the side facing the pointer

do {
    for diameter: CGFloat in [23, 28, 34] {
        let span = diameter + IslandModel.bubbleGap
        for step in 0...100 {
            let progress = CGFloat(step) / 100
            let drop = BubbleDrop(size: diameter, gap: IslandModel.bubbleGap, corner: 13, progress: progress)
            let outline = drop.path()
            if step == 100 {
                check(outline.isEmpty, "no trace of the bubble when the menu is exposed")
                continue
            }
            let bounds = outline.boundingRect
            check(abs(bounds.maxX - span * (1 - progress)) < 0.05, "the outer edge follows the pointer")
            check(bounds.minY >= -diameter / 2 - 2 && bounds.maxY <= diameter / 2 + 2,
                  "liquid neck fits inside the menu bar")
            check(abs(bounds.maxX - (span + drop.iconOffset)) < 0.05,
                  "the icon moves with the full-size outer rim")
            if step == 50 {
                check(outline.cgPath.contains(CGPoint(x: 0, y: diameter / 2 - 0.45)),
                      "the base is continuous at the midpoint")
                check(drop.diffusion > 0 && drop.diffusion < 1, "the entire icon blends into the island")
                let centre = span + drop.iconOffset - diameter / 2
                check(outline.cgPath.contains(CGPoint(x: centre, y: diameter / 2 - 0.15)) &&
                      outline.cgPath.contains(CGPoint(x: centre, y: -diameter / 2 + 0.15)),
                      "the disk keeps its vertical diameter halfway through")
            }
            if step == 0 {
                check(drop.iconOffset == 0 && bounds.minX == IslandModel.bubbleGap, "original button at rest")
            }
            if step >= 20 {
                check(outline.cgPath.contains(CGPoint(x: 0.1, y: 0)), "neck stays connected during the merge")
            }
        }
    }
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
    monitor.receive(event("PermissionRequest", turn: "other")!)
    check(monitor.status == CodexStatus(count: 2, needsPermission: false) && permissions == 0,
          "auto-review keeps both turns working without notifying")
    monitor.showPermissionRequests = true
    check(monitor.status?.needsPermission == false, "enabling manual alerts cannot replay old checks")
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
    restarted.receive(event("PermissionRequest", turn: "resumed")!)
    check(restarted.status == CodexStatus(count: 1, needsPermission: false),
          "a check arriving after restart restores activity without requesting attention")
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
    codex.onPermission = { [weak model] in model?.show(.codexPermission) }
    codex.receive(CodexEvent(kind: .permission, key: "one"))
    check(model.bubble == .download && model.alert == nil && model.codexPanelStatus?.needsPermission == false,
          "automatic review neither steals a bubble nor interrupts the current activity")
    codex.showPermissionRequests = true
    codex.receive(CodexEvent(kind: .permission, key: "one"))
    check(model.alert?.kind == .codexPermission, "manual request presents an alert")
    codex.showPermissionRequests = false
    check(model.alert == nil && model.bubble == .download, "disabling immediately clears a waiting alert")
    codex.showPermissionRequests = true
    codex.receive(CodexEvent(kind: .permission, key: "one"))
    model.swipe(.up)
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

do {
    let context = JSContext()!
    let harness = try String(contentsOfFile: "Tests/WebSpectrum.js", encoding: .utf8)
    let reader = try String(contentsOfFile: "Resources/WebSpectrum.js", encoding: .utf8)
    context.evaluateScript(harness)
    let result = context.evaluateScript("testSafariSpectrum(() => " + reader + ")")
    check(result?.toString() == "ok", "Safari spectrum handoff: " + (context.exception?.toString() ?? "unexpected result"))
}

do {
    check(WebSpectrum.decode("[[1,2,3,4,255]]") == [[1,2,3,4,255]], "five bands")
    for text in ["", "[]", "[[1,2,3,4]]", "[[1,2,3,4,-1]]", "[[1,2,3,4,256]]", String(repeating: "x",count:10000)] {
        check(WebSpectrum.decode(text) == nil, "invalid browser frames")
    }
    let m = AudioMeter(makeInput: { _ in fatalError("system input requested") })
    m.browserFrame([0.1,0.3,0.1,0.2,0.3])
    m.browserFrame([1,0,0,0,0])
    check(m.isReactive && m.read()[0]>0.5, "Browser bass reaches the bars")
    m.browserFrame([0,0,0,0,0])
    check(m.read().allSatisfy { $0 == 0 }, "silent on pause")
    m.browserFrame(nil)
    check(!m.isReactive, "returns to animation")
}

do {
    let player = page("[]")
    player.evaluateScript("""
    var detached={paused:false, ended:false, currentTime:2, duration:190, pause:function(){this.paused=true;}};
    var __dynamicIslandWeb29={media:function(){return detached;}};
    """)
    let track = BrowserSource.parse(player.evaluateScript(BrowserSource.readJS).toString())
    check(track?.isPlaying == true && track?.duration == 190, "detached Yandex audio is discovered")
    let pause = BrowserSource.controlJS(BrowserSource.toggleJS, key: track?.elementKey ?? "")
    check(player.evaluateScript(pause).toString() == "1" && player.evaluateScript("detached.paused").toBool(), "detached audio receives pause")
    for browser in [Browser.chrome, Browser.safari] {
        let query = WebSpectrum.readScript(browser: browser, window: 2, tab: 3, key: "a17")
        check(query.contains("tab 3 of window 2") && query.contains("https://music.yandex.ru'") && query.contains("https://www.youtube.com'") && !query.contains("URL of tb"), "poll only music sites in the selected tab")
        check(query.contains(browser == .safari ? "do JavaScript" : "execute tb javascript"), "per-browser syntax")
        check(WebSpectrum.readScript(browser: browser, window: 1, tab: 1, key: "'bad").isEmpty, "reject untrusted element keys")
    }
    check(!WebSpectrum.discovery(.edge, read: "probe").contains("island-install"), "unsupported browser has no audio probe")
}
do {
    let standalone = AudioMeter(makeInput: { _ in nil })
    let busy = AudioMeter(makeInput: { _ in nil })
    var weak: [Float] = []
    for i in 0..<100 {
        let t = 100 + Double(i) / 30
        let x = UInt8(26 + ((i / 6) % 2) * 5)
        let y = UInt8(19 + ((i / 5) % 2) * 7)
        standalone.browserBatch([[x,0,0,0,y]], at: t)
        busy.browserBatch([[x,UInt8((i*29)%255),UInt8((i*47)%255),255,y]], at: t)
        let a = standalone.read(at: t), b = busy.read(at: t)
        check(a[0] == b[0] && a[4] == b[4], "one band cannot suppress another")
        check(a[1] == 0 && a[2] == 0 && a[3] == 0, "no energy borrowed by unused bands")
        weak.append(a[0])
    }
    check(weak.max()! - weak.min()! > 0.15, "quiet changes below the former cutoff still move")
    let accents = AudioMeter(makeInput: { _ in nil })
    accents.browserBatch([[0,0,0,0,0]], at: 10)
    accents.browserBatch([[12,72,128,200,255]], at: 10.04)
    let peaks = accents.read(at: 10.04)
    check(zip(peaks, peaks.dropFirst()).allSatisfy { $0 < $1 }, "local maxima retain differences in strength")
    check(peaks[0] > 0.45 && peaks[2] < 0.78 && peaks[3] < 0.85, "retain soft detail and leave headroom on regular accents")
    check(peaks[4] > 0.85 && peaks[4] < 0.93, "even the loudest accent has headroom")
    for i in 1...90 {
        let t = 10.04 + Double(i) / 30
        accents.browserBatch([[12,72,128,200,255]], at: t)
    }
    check(accents.read(at: 13.04).allSatisfy { $0 < 0.25 }, "steady tones settle below the peaks")
    accents.browserBatch([[12,72,128,200,244]], at: 13.08)
    accents.browserBatch([[12,72,128,200,255]], at: 13.12)
    check(accents.read(at: 13.12)[4] < 0.4, "small fluctuations near full volume stay small")

    // A sustained, nonzero background should leave space between hits.
    // Two inputs at 15 Hz must decay as far as four at 30 Hz.
    func decay(_ fps: Int) -> [Float] {
        let meter = AudioMeter(makeInput: { _ in nil })
        meter.browserBatch([[90,90,90,90,90]], at: 0)
        meter.browserBatch([[220,220,220,220,220]], at: 1)
        return (0...fps / 2).map { i in
            let t = 1 + Double(i) / Double(fps)
            if i > 0 { meter.browserBatch([[90,90,90,90,90]], at: t) }
            return meter.read(at: t)[0]
        }
    }
    let fast = decay(30), slow = decay(15)
    check(fast[0] > 0.8 && fast[0] < 0.91, "a distinct attack leaves room above the bar")
    check(abs(fast[1] / fast[0] - 0.8) < 0.001, "classic first-frame release")
    check(abs(fast[4] - slow[2]) < 0.001, "decay tracks elapsed time across different browser rates")
    check(fast.last! < 0.04, "a steady background allows deep valleys between accents")

    busy.browserBatch([[0,0,0,0,0]], at: 104)
    check(busy.read(at: 104).allSatisfy { $0 == 0 }, "silence immediately yields zero targets")
    let original: [[UInt8]] = [[25,10,30,45,40],[210,20,25,30,35],[20,0,0,0,0]]
    busy.browserBatch(original, at: 105)
    let first = busy.read(at: 105.01)
    check(first == busy.read(at: 105.025), "multiple displays do not advance the same frame twice")
    check(busy.read(at: 105.04)[0] > first[0], "advance on the display's clock")
    busy.browserFrame(nil)
    check(!busy.isReactive && busy.read(at: 105.1).allSatisfy { $0 == 0 }, "late frames cannot animate a stopped player")
    busy.browserBatch(original, at: 106)
    check(busy.read(at: 107).allSatisfy { $0 == 0 }, "expired batches never replay")
}

// A missing decoder must be distinguished from a missing or muted element.
do {
    let context = page("[{__island:'p7',paused:false,ended:false,currentTime:2,readyState:4,volume:1,playbackRate:1}]")
    context.evaluateScript("var location={origin:'https://music.youtube.com'}; var __dynamicIslandWeb29={read:()=>''}")
    func status(_ key: String = "p7", _ app: Browser = .safari) -> String? {
        context.evaluateScript(WebSpectrum.readJS(browser: app, key: key))?.toString()
    }
    check(status() == "unavailable:2" && status("other") == "", "only the tagged playing element can request fallback")
    for flag in ["muted","paused","seeking","ended"] {
        context.evaluateScript("media[0].\(flag)=true")
        check(status() == "pause", "no browser capture for \(flag) media")
        context.evaluateScript("media[0].\(flag)=false")
    }
    context.evaluateScript("__dynamicIslandWeb29.read=()=>'unavailable:99'")
    check(status() == "" && status("other") == "", "a page hook cannot request process capture")
    context.evaluateScript("__dynamicIslandWeb29.read=()=>'';media[0].readyState=1")
    check(status() == "pause", "no capture while loading")
    context.evaluateScript("media[0].readyState=4;__dynamicIslandWeb29.read=()=>'[[0,0,0,0,0]]'")
    check(status() == "[[0,0,0,0,0]]", "real silence is a direct frame")
    check(status("p7", .edge) == "unavailable:2", "a browser without a direct source must also match the playing element")
    context.evaluateScript("location.origin='https://other.example'")
    check(status() == "unavailable:2", "unsupported origins cannot supply direct levels")
}

do {
    let suite = "island-routes-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "useSystemAudioForVisualizer")
    let settings = Settings(defaults: defaults)
    check(settings.reactiveViz && !settings.captureIfNeeded, "old direct mode never opts into process capture on upgrade")
    settings.captureIfNeeded = true
    let discovery = DeferredScripts(), reader = DeferredScripts()
    let source = BrowserSource(.chrome, runner: discovery, isRunning: { true })
    let media = NowPlaying(sources: [source])
    let started = DispatchSemaphore(value: 0), stopped = DispatchSemaphore(value: 0)
    let inputs = CurrentValueSubject<[AudioObjectID], Never>([45])
    var resolved: [String] = []
    let meter = AudioMeter { _ in
        SimulatedTap(start: { _ in started.signal() }, stop: { stopped.signal() })
    }
    var now: TimeInterval = 100
    let router = VisualizerRouter(media, meter, settings, runner: reader, clock: { now }) { id in
        resolved.append(id)
        return inputs.eraseToAnyPublisher()
    }
    defer { source.setRunning(false); withExtendedLifetime(router) {}; WebSpectrum.enabled = nil }
    meter.setBarsVisible(true, for: ObjectIdentifier(media))
    source.setRunning(true)
    discovery.answer(0, playing: true)
    var next = 0
    func respond(_ answer: String, after: TimeInterval = 0.75) {
        now += after
        for _ in 0..<30 where reader.reads.count <= next { spin(0.012) }
        guard reader.reads.indices.contains(next) else { return check(false, "browser probe scheduled") }
        let payload = answer == "unavailable" ? "unavailable:" + String(now) : answer
        reader.reads[next](NSAppleEventDescriptor(string: payload), nil)
        next += 1
    }
    for _ in 0..<5 { respond("unavailable:5") }
    check(resolved.isEmpty, "a stationary playhead never authorizes browser capture")
    respond("[[12,34,56,78,90]]")
    check(meter.isReactive && resolved.isEmpty, "direct levels have priority")
    respond("unavailable")
    respond("unavailable")
    respond("pause")
    respond("")
    respond("unavailable")
    respond("[[0,0,0,0,0]]")
    check(resolved.isEmpty, "no tap on a short gap, pause, stale element or digital silence")
    for _ in 0..<3 { respond("unavailable") }
    check(resolved.isEmpty, "the browser needs a continuous grace period")
    respond("unavailable")
    check(resolved == [Browser.chrome.bundleID] && started.wait(timeout: .now() + 1) == .success,
          "persistent missing levels start just the selected browser")
    respond("[[0,0,0,0,0],[205,40,10,0,0]]")
    check(stopped.wait(timeout: .now() + 1) == .success && meter.isReactive &&
          meter.read(at: ProcessInfo.processInfo.systemUptime + 0.05)[0] > 0.5,
          "direct frames survive delayed audio teardown")
    inputs.send([46])
    check(started.wait(timeout: .now() + 0.05) == .timedOut, "old browser processes cannot restart capture")
    for _ in 0..<4 { respond("unavailable") }
    check(started.wait(timeout: .now() + 1) == .success, "a subsequent sustained gap may restart capture")
    respond("pause")
    check(stopped.wait(timeout: .now() + 1) == .success, "browser pause closes the input immediately")
    for _ in 0..<4 { respond("unavailable") }
    check(started.wait(timeout: .now() + 1) == .success, "missing data after resume")
    settings.captureIfNeeded = false
    check(stopped.wait(timeout: .now() + 1) == .success, "turning off only fallback closes an active browser tap")
    for _ in 0..<4 { respond("unavailable") }
    check(resolved.count == 3, "disabled fallback never requests another helper")
    respond("[[0,84,0,0,0]]")
    check(meter.isReactive, "turning off fallback preserves direct mode")
    spin(0.12)
    source.setRunning(false)
    reader.reads.last?(NSAppleEventDescriptor(string: "[[255,45,43,0,0]]"), nil)
    check(!meter.isReactive, "late page replies cannot outlive the selected source")
}

do {
    WebSpectrum.enabled = true
    defer { WebSpectrum.enabled = nil }
    let runner = DeferredScripts()
    let source = BrowserSource(.chrome, runner: runner, isRunning: { true })
    source.setRunning(true)
    runner.answer(0, playing: true)
    source.poll()
    check(runner.readScripts[1].contains("tab 8 of window 2") && !runner.readScripts[1].contains("repeat with w"), "probe a known active player without rescanning every tab")
    runner.reads[1](.init(string: #"{"t":"test","k":"player7","cur":1,"dur":120,"playing":false}"#), nil)
    check(runner.readScripts.count == 3 && runner.readScripts[2].contains("repeat with w"), "rescan immediately on pause or handoff")
    source.setRunning(false)
}

print(failures == 0 ? "All checks passed" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
