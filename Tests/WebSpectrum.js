// Synthetic fragments, no real audio. Execute the production page script in a JSContext.
function testSafariSpectrum(install) {
    const assert = (ok, message) => { if (!ok) throw Error(message) }
    const u32 = n => [n >>> 24, (n >>> 16) & 255, (n >>> 8) & 255, n & 255]
    const box = (name, ...fields) => {
        const body = fields.flat()
        return [...u32(8 + body.length), ...Array.from(name, c => c.charCodeAt(0)), ...body]
    }
    const header = [
        ...box('ftyp', u32(0)),
        ...box('moov', box('mdhd', Array(12).fill(0), u32(48000)),
            box('esds', u32(0), [3, 22, 0, 1, 0, 4, 17], Array(13).fill(0), [5, 2, 17, 144]))
    ]
    function fragment(at, tone, tail = false) {
        const traf = box('traf', box('tfhd', u32(0x20008), u32(1), u32(1024)),
            box('tfdt', u32(0), u32(at)),
            box('trun', u32(tail ? 0x301 : 0x201), u32(1), u32(0), tail ? u32(224) : [], u32(1)))
        return [...box('moof', traf), ...box('mdat', [tone])]
    }
    const videos = [], durations = []
    let appended = 0, serial = 0
    class SourceBuffer {
        appendBuffer() { appended++ }
    }
    class MediaSource {
        addSourceBuffer() { return new SourceBuffer() }
    }
    class AudioDecoder {
        constructor({output}) { this.output = output; this.decodeQueueSize = 0 }
        configure() {}
        close() { this.state = 'closed' }
        decode(chunk) {
            durations.push(chunk.duration)
            this.output({
                numberOfFrames: 1024, numberOfChannels: 1, sampleRate: 48000, timestamp: chunk.timestamp,
                copyTo(x) { for (let i = 0; i < x.length; i++) x[i] = Math.sin(2*Math.PI*chunk.data[0]*i/1024) },
                close() {}
            })
        }
    }
    const create = () => 'blob:' + (++serial)
    Object.assign(globalThis, {
        window: globalThis, top: globalThis, location: {origin:'https://music.youtube.com'},
        performance: {now: () => 1}, HTMLMediaElement: class {}, URL: {createObjectURL: create},
        MediaSource, SourceBuffer, AudioDecoder, EncodedAudioChunk: class {constructor(o) {Object.assign(this, o)}},
        document: {querySelectorAll: () => videos, querySelector: sel => sel === '.ad-showing' ? null : videos[0]},
        setInterval() {}, clearInterval() {}, addEventListener() {}, removeEventListener() {}
    })
    const add = MediaSource.prototype.addSourceBuffer, append = SourceBuffer.prototype.appendBuffer
    assert(install() === 'ready', 'install Safari reader')
    const bridge = window.__dynamicIslandWeb29
    function queue(id, tone, split) {
        const source = new MediaSource()
        const video = {__island:id, currentSrc:URL.createObjectURL(source), isConnected:true,
            currentTime:0, playbackRate:1, readyState:4, volume:1}
        videos.push(video)
        const b = source.addSourceBuffer('audio/mp4; codecs="mp4a.40.2"')
        const first = new Uint8Array([...header, ...fragment(0, tone)])
        if (split) b.appendBuffer(first.subarray(0, 3))
        b.appendBuffer(first.subarray(split ? 3 : 0))
        b.appendBuffer(new Uint8Array(fragment(1024, tone, true)))
        return video
    }
    const peak = id => {
        const frames = JSON.parse(bridge.read(id) || '[]')
        return frames.length ? frames[0].indexOf(Math.max(...frames[0])) : -1
    }
    const a = queue('a', 2, false)
    assert(peak('a') === 0, 'short AAC tail must preserve earlier frames')
    const b = queue('b', 160, true)
    assert(peak('a') === 0, 'preload must not replace current levels')
    a.isConnected = false
    assert(peak('a') === -1 && peak('b') === 4, 'queued audio belongs to its own player')
    b.currentTime = 1024 / 48000
    assert(peak('b') === 4 && durations.join() === '21333,4667,21333,4667', 'explicit AAC duration')
    b.mediaKeys = {}
    assert(peak('b') === -1, 'skip protected media')
    b.mediaKeys = null
    b.currentSrc = 'blob:other'
    assert(peak('b') === -1, 'never replay old levels for a reused player')
    bridge.detach()
    assert(appended === 5 && URL.createObjectURL === create && MediaSource.prototype.addSourceBuffer === add &&
        SourceBuffer.prototype.appendBuffer === append, 'original player calls and methods preserved')
    return 'ok'
}
