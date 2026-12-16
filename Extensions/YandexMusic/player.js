// No background process, network requests, audio storage, or extension APIs.
// Return numeric player state and five frequency bands on request only.
(() => {
  'use strict'
  if (window !== top || location.origin !== 'https://music.yandex.ru') return
  const port = 'di-yandex-player-29'
  const original = HTMLMediaElement.prototype.play
  let player, ctx, stream, input, analyser, idle, url, ready = false
  let generation = 0
  function release() {
    clearTimeout(idle)
    input?.disconnect()
    for (const track of stream?.getTracks() || []) track.stop()
    ctx?.close().catch(() => {})
    ctx = stream = input = analyser = url = null
    ready = false
  }
  function select(v) {
    if (v === player) return
    release()
    if (player) {
      player.removeEventListener('pause', release)
      player.removeEventListener('emptied', release)
    }
    player = v
    generation++
    v.addEventListener('pause', release)
    v.addEventListener('emptied', release)
  }
  HTMLMediaElement.prototype.play = function () {
    const result = original.apply(this, arguments)
    try { if (this.tagName === 'AUDIO') select(this) } catch {}
    return result
  }
  function bands(v) {
    if (v.mediaKeys || v.webkitKeys || v.srcObject || v.muted || v.volume === 0 ||
        v.paused || v.ended || v.readyState < 3 || !v.currentSrc || v.seeking) {
      release()
      return null
    }
    if (url !== v.currentSrc || !stream?.getAudioTracks().some(t => t.readyState === 'live')) {
      release()
      stream = v.captureStream()
      if (stream.getVideoTracks().length || !stream.getAudioTracks().length) { release(); return null }
      ctx = new AudioContext()
      analyser = ctx.createAnalyser()
      analyser.fftSize = 2048
      analyser.smoothingTimeConstant = 0.2
      analyser.minDecibels = -94
      analyser.maxDecibels = -20
      input = ctx.createMediaStreamSource(stream)
      input.connect(analyser)
      url = v.currentSrc
      ctx.resume().catch(() => {})
    }
    clearTimeout(idle)
    idle = setTimeout(release, 3500)
    if (ctx.state !== 'running') return null
    const data = new Uint8Array(analyser.frequencyBinCount)
    analyser.getByteFrequencyData(data)
    const edges = [40, 160, 500, 1500, 5000, 12000].map(x => Math.ceil(x * analyser.fftSize / ctx.sampleRate))
    const levels = edges.slice(0, 5).map((start, i) => Math.max(...data.subarray(start, edges[i+1])))
    if (!ready && !levels.some(x => x > 0)) return null
    ready = true
    return levels
  }
  // A transient DOM node bridges the isolated browser and page script worlds.
  // No URL, audio buffer, account data, or privileged channel is exposed.
  document.addEventListener(port, event => {
    const node = event.target
    if (!(node instanceof HTMLMetaElement) || node.name !== port) return
    node.content = 'ready'
    const v = player
    if (!v) return
    try {
      const command = node.dataset.command
      const state = [generation,v.currentTime,v.duration,v.playbackRate,v.paused,v.ended,
                     v.muted,v.volume,v.readyState,v.seeking]
      if (command === 'state') node.content = JSON.stringify(state)
      else if (String(generation) === node.dataset.source) {
        if (command === 'levels') node.content = JSON.stringify(bands(v))
        else if (command === 'pause') v.pause()
        else if (command === 'play') v.play().catch(() => {})
        else if (command === 'seek') {
          const t = Number(node.dataset.time)
          if (Number.isFinite(t) && t >= 0 && t <= v.duration) v.currentTime = t
        }
      }
    } catch { release() }
  }, true)
  window.addEventListener('pagehide', release)
})()
