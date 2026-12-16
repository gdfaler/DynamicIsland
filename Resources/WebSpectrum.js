(()=>{
'use strict'
const yandex=['https://music.yandex.ru','https://music.yandex.com','https://music.yandex.kz','https://music.yandex.by'].includes(location.origin)
if(window!==top || !(yandex || ['https://music.youtube.com','https://www.youtube.com','https://youtube.com','https://m.youtube.com'].includes(location.origin)))return ''
const key='__dynamicIslandWeb29'
const canStream=typeof HTMLMediaElement.prototype.captureStream==='function'
const version=yandex||canStream?30:35
if(window[key]?.version===version){window[key].refresh();return 'ready'}
window[key]?.detach?.()
const need=(ok,why)=>{if(!ok)throw Error(why)}
let last=performance.now(),disposed=false
const fresh=()=>!disposed && performance.now()-last<24000
const levelsFor=(samples,rate,second)=>measure(samples.subarray(Math.floor(rate*second),Math.floor(rate*second)+1024),rate)
// Reuse one FFT plan and its work arrays. No PCM samples are retained.
let plan
function fftPlan(){
  const n=1024,win=new Float32Array(n),order=new Uint16Array(n)
  const re=new Float32Array(n),im=new Float32Array(n)
  for(let i=0,j=0;i<n;i++){
    win[i]=.5-.5*Math.cos(2*Math.PI*i/n)
    order[i]=j
    let k=n/2
    for(;j&k;k>>=1)j^=k
    j|=k
  }
  const stages=[]
  for(let span=2;span<=n;span*=2){
    const cos=new Float32Array(span/2),sin=new Float32Array(span/2)
    for(let j=0;j<span/2;j++){
      cos[j]=Math.cos(-2*Math.PI*j/span)
      sin[j]=Math.sin(-2*Math.PI*j/span)
    }
    stages.push({span,cos,sin})
  }
  return {n,win,order,re,im,stages}
}
function measure(x, sampleRate) {
    const {n,win,order,re,im,stages}=plan??=fftPlan()
    for(let i=0;i<n;i++)re[order[i]]=(x[i]||0)*win[i]
    for(const {span,cos,sin} of stages){
        for(let j=0;j<span/2;j++){
            const c=cos[j],s=sin[j]
            for(let a=j;a<n;a+=span){
                const b=a+span/2, r=re[b]*c-im[b]*s, m=re[b]*s+im[b]*c
                re[b]=re[a]-r; im[b]=im[a]-m
                re[a]+=r; im[a]+=m
            }
        }
    }
    const cutoff=[40,160,500,1500,5000,12000].map(hz=>Math.ceil(hz*n/sampleRate))
    const levels=cutoff.slice(0,5).map((k,i)=>{
        let power=0
        for(let j=k;j<cutoff[i+1];j++)power+=re[j]*re[j]+im[j]*im[j]
        const db=10*Math.log10(1e-15+power/65536)
        return Math.round(Math.max(0,Math.min(255,(db+88)*255/88)))
    })
    im.fill(0);re.fill(0)
    return levels
}
function trackAAC(active) {
  const levels=new Map()
  let decoder,scale,rest=new Uint8Array(),remaining=0,sizes=[],durations=[],next=0,ticks=0,step=0,then=false
  let offset=0
  function stop(){then=true;if(decoder&&decoder.state!=='closed')decoder.close();rest=new Uint8Array();levels.clear()}
  function fail(){stop()}
  function configure(asc){
    if(decoder)return
    need(asc.length>=2&&asc[0]>>3===2,'not AAC-LC')
    decoder=new AudioDecoder({error:fail,output(data){
      try{
        if(then||!active())return
        need(data.numberOfFrames<=4096&&data.numberOfChannels<=2,'frame')
        const x=new Float32Array(data.numberOfFrames)
        data.copyTo(x,{planeIndex:0,format:'f32-planar'})
        const time=data.timestamp/1e6
        const values=measure(x,data.sampleRate)
        levels.set(Math.round(time*scale/1024),values)
        if(levels.size>18000)levels.delete(levels.keys().next().value)
      }catch(e){fail(e)}finally{data.close()}
    }})
    decoder.configure({codec:'mp4a.40.2',sampleRate:scale,numberOfChannels:2,description:asc})
  }
  function consume(raw,tsOffset){
    if(then||!active())return
    try{
      const slice=ArrayBuffer.isView(raw)?new Uint8Array(raw.buffer,raw.byteOffset,raw.byteLength):new Uint8Array(raw)
      need(slice.length+rest.length<4194304,'too large')
      const b=new Uint8Array(slice.length+rest.length);b.set(rest);b.set(slice,rest.length)
      const d=new DataView(b.buffer),u=i=>d.getUint32(i)
      function metadata(i,end,depth){
        need(depth<9,'metadata depth')
        while(i+8<=end){
          const n=u(i),p=i+8,bound=i+n,kind=String.fromCharCode(...b.subarray(i+4,i+8))
          need(n>=8&&bound<=end,'bounds')
          need(!['sinf','pssh','tenc','senc','saio','saiz','enca','uuid'].includes(kind),'protected or unknown')
          if(['moov','trak','mdia','minf','stbl','moof','traf','mp4a','stsd'].includes(kind)){
            metadata(p+(kind==='mp4a'?28:kind==='stsd'?8:0),bound,depth+1)
          }else if(kind==='mdhd'){
            scale=u(p+(b[p]?20:12));need(scale===44100||scale===48000,'timescale')
          }else if(kind==='esds'){
            let a=p+4
            function descriptor(id){
              need(b[a++]===id,'AAC descriptor')
              let len=0
              for(let j=0;j<4&&a<bound;j++){let v=b[a++];len=len*128+(v&127);if(!(v&128))return len}
              throw Error('descriptor size')
            }
            descriptor(3);a+=3;descriptor(4);a+=13;const len=descriptor(5)
            need(len<=64&&a+len<=bound,'AAC config')
            configure(b.subarray(a,a+len))
          }else if(kind==='tfhd'){
            const flags=u(p)
            const pos=p+8+((flags&2)?4:0)
            need((flags&~0x2003a)===0&&pos+((flags&8)?4:0)<=bound,'fragment flags')
            step=flags&8?u(pos):0
          }else if(kind==='tfdt'){
            ticks=b[p]?Number(d.getBigUint64(p+4)):u(p+4)
          }else if(kind==='trun'){
            const flags=u(p),count=u(p+4)
            // Final fragments can carry an explicit duration per sample to trim the last frame.
            const explicit=flags===0x301,stride=explicit?8:4
            need((flags===0x201||explicit)&&count>0&&count<=8192&&p+12+stride*count<=bound,'sample layout')
            need(next===sizes.length,'unfinished segment')
            sizes=[];durations=[];next=0
            for(let j=0;j<count;j++){
              const pos=p+12+stride*j,duration=explicit?u(pos):step,len=u(pos+stride-4)
              need(duration>0&&duration<=1024&&len>0&&len<=65536,'sample size or duration')
              sizes.push(len);durations.push(duration)
            }
          }
          i=bound
        }
      }
      let start=0
      while(start<b.length){
        if(remaining){
          while(next<sizes.length){
            const len=sizes[next],duration=durations[next]
            if(start+len>b.length){rest=b.slice(start);return}
            need(len<=remaining,'audio boundary')
            const t=ticks/scale+offset
            if(t>=-0.1&&t<86400&&active()){
              need(!!decoder&&decoder.decodeQueueSize<5500,'decoder capacity')
              decoder.decode(new EncodedAudioChunk({type:'key',timestamp:Math.round(1e6*t),duration:Math.round(duration*1e6/scale),data:b.subarray(start,start+len)}))

            }
            ticks+=duration;start+=len;next++;remaining-=len
          }
          need(remaining===0,'extra bytes')
          continue
        }
        if(start+8>b.length)break
        const n=u(start),kind=String.fromCharCode(...b.subarray(start+4,start+8))
        need(n>=8&&n<4194304,'box size')
        if(kind==='mdat'){
          need(sizes.length>0&&next===0,'missing sizes')
          remaining=n-8;start+=8;offset=Number(tsOffset||0);continue
        }
        if(start+n>b.length)break
        if(['moof','moov','pssh','senc','sinf','uuid'].includes(kind))metadata(start,start+n,0)
        start+=n
      }
      rest=b.slice(start)
    }catch(e){fail(e)}
  }
  return {stop,consume,read(t){
    if(then||!scale||!active())return null
    return levels.get(Math.floor(t*scale/1024))||null
  }}
}
// WebM audio only. Retain incomplete EBML elements between MSE appends.
// Segment and Cluster may be larger than the available data or have unknown length.
function opusReader(active){
  let rest=new Uint8Array(), clock=0, unit=1e-3, track=1, codec='', channels=0
  let decoder=null, stopped=false, shift=0
  const levels=new Map()
  function stop(){
    stopped=true
    if(decoder&&decoder.state!=='closed')decoder.close()
    rest=new Uint8Array()
    levels.clear()
  }
  function configure(header){
    need(!decoder&&codec==='A_OPUS'&&header.length>=19&&header.length<=256,'codec')
    need(String.fromCharCode(...header.subarray(0,8))==='OpusHead','header')
    channels=header[9]
    need(channels===1||channels===2,'channels')
    decoder=new AudioDecoder({error:stop,output(frame){
      try{
        if(stopped||!active())return
        need(frame.numberOfFrames<=5760,'frame')
        const x=new Float32Array(frame.numberOfFrames)
        frame.copyTo(x,{planeIndex:0,format:'f32-planar'})
        const bands=measure(x,frame.sampleRate)
        const start=Math.round(frame.timestamp/10000)
        const count=Math.max(1,Math.round(frame.numberOfFrames*100/frame.sampleRate))
        for(let k=0;k<count;k++){
          levels.set(start+k,bands)
          if(levels.size>36000)levels.delete(levels.keys().next().value)
        }
      }catch{stop()}finally{frame.close()}
    }})
    decoder.configure({codec:'opus',sampleRate:48000,numberOfChannels:channels,description:header})
  }
  function consume(bytes,offset){
    if(!active()||stopped)return
    try{
      need(rest.length+bytes.length<4194304,'packet too large')
      const b=new Uint8Array(rest.length+bytes.length)
      b.set(rest);b.set(bytes,rest.length)
      const d=new DataView(b.buffer)
      function vint(k,end,identifier){
        if(k>=end)return
        const size=Math.clz32(b[k])-23
        need(size>0&&size<=(identifier?4:8),'EBML')
        if(k+size>end)return
        let x=b[k]&(identifier?255:255>>size)
        for(let j=1;j<size;j++)x=x*256+b[k+j]
        return [x,size]
      }
      function walk(i,end,depth){
        need(depth<7,'invalid nesting')
        while(i<end){
          const h=vint(i,end,true)
          if(!h)break
          const s=vint(i+h[1],end,false)
          if(!s)break
          const id=h[0],p=i+h[1]+s[1],finish=p+s[0]
          if(id===0x18538067||id===0x1f43b675){
            if(id===0x1f43b675){clock=0;shift=Number(offset)||0}
            i=p;continue
          }
          need(s[0]<=2097152,'unsupported element')
          if(finish>end)break
          const uint=()=>{need(finish-p<=8,'integer');let v=0;for(let k=p;k<finish;k++)v=v*256+b[k];return v}
          need(![0x6d80,0x6240,0x5035,0x47e2].includes(id),'protected')
          if([0x1549a966,0x1654ae6b,0xae,0xa0].includes(id))need(walk(p,finish,depth+1)===finish,'metadata')
          if(id===0x2ad7b1)unit=uint()/1e9
          if(id===0xd7)track=uint()
          if(id===0x86){need(s[0]<32,'codec');codec=String.fromCharCode(...b.subarray(p,finish))}
          if(id===0x63a2)configure(b.slice(p,finish))
          if(id===0xe7)clock=uint()
          if(id===0xa3||id===0xa1){
            const no=vint(p,finish,false)
            need(no&&no[0]===track&&p+no[1]+3<finish&&s[0]<65536,'block')
            const q=p+no[1]
            need(!(b[q+2]&6)&&decoder&&decoder.decodeQueueSize<5500,'unsupported packet')
            const t=shift+(clock+d.getInt16(q+0))*unit
            if(Number.isFinite(t)&&t>=-1&&t<86400)
              decoder.decode(new EncodedAudioChunk({type:'key',timestamp:Math.round(1e6*t),data:b.subarray(q+3,finish)}))
          }
          i=finish
        }
        return i
      }
      rest=b.slice(walk(0,b.length,0))
    }catch{stop()}
  }
  function read(t){
    if(stopped||!active())return null
    const k=Math.floor(t*100)
    return levels.get(k)||levels.get(k-1)||null
  }
  return {stop,consume,read}
}
// Pass the original data to the player untouched. Only decode supported open audio.
function youtubeSource(){
  if(typeof AudioDecoder!=='function'||typeof SourceBuffer!=='function'||typeof MediaSource!=='function')return null
  const originalAdd=MediaSource.prototype.addSourceBuffer,originalAppend=SourceBuffer.prototype.appendBuffer
  // A queued song may already have its own player while the old one is still visible.
  const originalURL=URL.createObjectURL,urls=new WeakMap(),buffers=new WeakMap(),items=new Map()
  function createURL(source){
    const url=originalURL.apply(this,arguments)
    if(source instanceof MediaSource)urls.set(source,url)
    return url
  }
  function clear(buf){items.get(buf)?.reader.stop();items.delete(buf)}
  function add(mime){
    const buf=originalAdd.apply(this,arguments)
    try{
      if(typeof mime==='string'&&mime.startsWith('audio/')){
        const mp4=mime.startsWith('audio/mp4')&&mime.includes('mp4a.40.2')
        if(mp4||(mime.startsWith('audio/webm')&&mime.toLowerCase().includes('opus')))
          buffers.set(buf,{mp4,url:urls.get(this),prefix:null})
      }
    }catch{}
    return buf
  }
  function video(url){
    const players=document.querySelectorAll('video')
    // The page may have created its URL before we connected.
    if(!url)return players.length===1?players[0]:null
    return Array.from(players).find(v=>(v.currentSrc||v.src)===url)
  }
  function append(data){
    const result=originalAppend.apply(this,arguments)
    try{
      const state=buffers.get(this)
      if(!state||!fresh())return result
      let a=ArrayBuffer.isView(data)?new Uint8Array(data.buffer,data.byteOffset,data.byteLength):new Uint8Array(data)
      if(state.prefix){
        const prefix=state.prefix
        state.prefix=null
        if(prefix.length+a.length>=4194304)return result
        const joined=new Uint8Array(prefix.length+a.length)
        joined.set(prefix);joined.set(a,prefix.length);a=joined
      }
      // MSE can split the first box signature across appends. Save at most seven bytes.
      if(!items.has(this)&&a.length<(state.mp4?8:4)){state.prefix=a.slice();return result}
      const k=String.fromCharCode(...a.subarray(4,8))
      const isStart=state.mp4?(k==='ftyp'||(k==='moov'&&!items.has(this))):
          a[0]===26&&a[1]===69&&a[2]===223&&a[3]===163
      if(isStart){
        clear(this)
        const v=video(state.url)
        if(!v||v.mediaKeys||v.webkitKeys||document.querySelector('.ad-showing'))return result
        const current=v.currentSrc||v.src
        if(!current)return result
        const valid=()=>fresh()&&v.isConnected&&!v.mediaKeys&&!v.webkitKeys&&(v.currentSrc||v.src)===current
        const reader=state.mp4?trackAAC(valid):opusReader(valid)
        if(items.size>=3)clear(items.keys().next().value)
        items.set(this,{v,valid,reader})
      }
      const item=items.get(this)
      if(item){
        if(item.valid())item.reader.consume(a,this.timestampOffset)
        else clear(this)
      }
    }catch{clear(this)}
    return result
  }
  function read(id){
    if(document.querySelector('.ad-showing'))return ''
    for(const {v,reader,valid} of Array.from(items.values()).reverse()){
      if(v.__island!==id||!valid())continue
      const output=batch(v,reader.read)
      if(output)return output
    }
    return ''
  }
  function stop(){
    for(const buf of items.keys())clear(buf)
    if(URL.createObjectURL===createURL)URL.createObjectURL=originalURL
    if(MediaSource.prototype.addSourceBuffer===add)MediaSource.prototype.addSourceBuffer=originalAdd
    if(SourceBuffer.prototype.appendBuffer===append)SourceBuffer.prototype.appendBuffer=originalAppend
  }
  URL.createObjectURL=createURL
  MediaSource.prototype.addSourceBuffer=add
  SourceBuffer.prototype.appendBuffer=append
  return {read,stop}
}
// Chrome isolates Apple Events from the scripts of a site. Use the selected
// HTML media element directly and never change routing, volume, or playback.
function chromeVideoSource(){
  let lastUse=0,data,edges
  let ctx,input,stream,fft,element,url='',positive=false,failedUntil=0
  function stop(){
    input?.disconnect()
    stream?.removeEventListener('addtrack',dropVideo)
    for(const t of stream?.getTracks()||[])t.stop()
    ctx?.close().catch(()=>{})
    ctx=null;input=null;stream=null;fft=null;element=null;url='';positive=false
  }
  function dropVideo(event){if(event.track.kind!=='audio')event.track.stop()}
  function read(id){
    lastUse=performance.now()
    const v=element?.isConnected&&element.__island===id?element:[...document.querySelectorAll('video,audio')].find(x=>x.__island===id)
    if(!v||!v.currentSrc||v.srcObject||v.mediaKeys||v.webkitKeys||document.querySelector('.ad-showing')){
      stop();return ''
    }
    if(v.paused||v.ended||v.seeking||v.readyState<3||v.muted||v.volume===0)return 'pause'
    if(performance.now()<failedUntil)return ''
    if(v!==element||url!==v.currentSrc||!stream?.getAudioTracks().some(t=>t.readyState==='live')){
      stop()
      try{
        stream=v.captureStream()
        stream.addEventListener('addtrack',dropVideo)
        for(const t of stream.getVideoTracks())t.stop()
        const audio=stream.getAudioTracks()
        if(!audio.length)throw Error('no audio')
        ctx=new AudioContext()
        input=ctx.createMediaStreamSource(new MediaStream(audio))
        fft=ctx.createAnalyser();fft.fftSize=2048;fft.smoothingTimeConstant=0.16
        fft.minDecibels=-94;fft.maxDecibels=-14
        data=new Uint8Array(fft.frequencyBinCount)
        edges=[40,160,500,1500,5000,12000].map(hz=>Math.ceil(hz*fft.fftSize/ctx.sampleRate))
        input.connect(fft)
        element=v;url=v.currentSrc
        ctx.resume().catch(()=>{})
      }catch{stop();failedUntil=performance.now()+3000;return ''}
    }
    if(ctx.state!=='running')return ''
    fft.getByteFrequencyData(data)
    const result=edges.slice(0,5).map((i,j)=>{
      let peak=0
      for(;i<edges[j+1]&&i<data.length;i++)peak=Math.max(peak,data[i])
      return peak
    })
    if(!positive&&!result.some(x=>x>0))return ''
    positive=true
    return JSON.stringify([result])
  }
  return {read,stop,idle(){if(stream&&performance.now()-lastUse>2000)stop()}}
}
// Safari has no HTMLMediaElement.captureStream. Only try a public CORS
// response for an active, unprotected audio element. Probe the container
// first, then read just the remainder. Never retry a failed track.
async function decodeYandex(player,signal){
  const source=player.currentSrc,url=new URL(source),cap=8000000
  const valid=()=>fresh()&&!signal.aborted&&!player.paused&&!player.ended&&!player.mediaKeys&&!player.webkitKeys&&player.currentSrc===source
  if(!valid()||player.crossOrigin!=='anonymous'||url.protocol!=='https:'||url.port||url.username||url.password||
     !/\.(yandex\.net|yandex\.ru|yandexmusic\.net|yandex\.com)$/.test(url.hostname)||
     !(player.duration>0&&player.duration<=600))return
  async function part(start,end){
    const response=await fetch(url,{signal,credentials:'omit',mode:'cors',redirect:'error',referrerPolicy:'no-referrer',
      cache:'no-store',headers:{Range:'bytes='+start+'-'+end}})
    const n=Number(response.headers.get('Content-Length'))
    const limit=end-start+1
    if(!response.body||response.status!==206||!Number.isSafeInteger(n)||n<=0||n>limit||!valid()){
      await response.body?.cancel()
      return null
    }
    const bytes=new Uint8Array(n), reader=response.body.getReader()
    let used=0
    try{
      while(used<n){
        const {value,done}=await reader.read()
        if(done)break
        if(used+value.length>n||!valid())return null
        bytes.set(value,used);used+=value.length
      }
    }finally{await reader.cancel().catch(()=>{})}
    return used===n&&valid()?bytes:null
  }
  const head=await part(0,1023)
  if(!head||head.length!==1024||!valid())return
  const mp4=String.fromCharCode(...head.subarray(4,8))==='ftyp'
  if(!mp4&&String.fromCharCode(...head.subarray(0,3))!=='ID3'&&!(head[0]===255&&(head[1]&224)===224))return
  const tail=await part(head.length,cap-1)
  if(!tail||tail.length+head.length>=cap||!valid())return
  const bytes=new Uint8Array(head.length+tail.length)
  bytes.set(head);bytes.set(tail,head.length)
  if(mp4){
    const view=new DataView(bytes.buffer)
    let audio=false
    for(let at=0;at+8<=bytes.length;){
      const size=view.getUint32(at),box=String.fromCharCode(...bytes.subarray(at+4,at+8))
      if(size<8||size>bytes.length-at||box==='pssh')return
      if(box==='moov'){
        if(size>1500000)return
        const header=new TextDecoder('latin1').decode(bytes.subarray(at,at+size))
        if(!header.includes('mp4a')||/enca|sinf|pssh|tenc/.test(header))return
        audio=true
      }
      at+=size
    }
    if(!audio)return
  }
  if(!valid())return
  const ctx=new OfflineAudioContext(1,1,24000)
  const sample=await ctx.decodeAudioData(bytes.buffer)
  if(!valid()||Math.abs(sample.duration-player.duration)>1.5)return
  return sample
}
// The Yandex audio element may live outside the DOM. Never replace its output.
function yandexSource(){
  const proto=HTMLMediaElement.prototype,original=proto.play
  let current,source='',loading,cache
  const attempted=new Set()
  function cancel(){loading?.abort();loading=null}
  function reset(){
    cancel()
    cache=null
    source=''
  }
  function release(){
    reset()
    if(!current)return
    current.removeEventListener('pause',cancel)
    current.removeEventListener('ended',cancel)
    current.removeEventListener('emptied',reset)
    current=null
  }
  function select(v){
    if(current===v)return
    release()
    current=v
    v.addEventListener('pause',cancel)
    v.addEventListener('ended',cancel)
    v.addEventListener('emptied',reset)
  }
  function track(){
    const result=original.apply(this,arguments)
    try{if(fresh()&&this.tagName==='AUDIO')select(this)}catch{}
    return result
  }
  function stop(){
    if(proto.play===track)proto.play=original
    release()
    attempted.clear()
  }
  function read(id){
    const v=current?.__island===id?current:[...document.querySelectorAll('audio')].find(x=>x.__island===id)
    if(!v||v.mediaKeys||v.webkitKeys||v.srcObject||!v.currentSrc){reset();return ''}
    if(v.paused||v.ended||v.seeking||v.readyState<3||v.muted||v.volume===0)return 'pause'
    select(v)
    if(source!==v.currentSrc){
      reset()
      source=v.currentSrc
    }
    if(!v.captureStream&&!cache&&!loading){
      const m=navigator.mediaSession?.metadata
      const trackKey=String(v.duration)+'|'+(m?.artist||'')+'|'+(m?.title||'')
      if(attempted.has(trackKey))return ''
      if(attempted.size>=80)attempted.delete(attempted.values().next().value)
      attempted.add(trackKey)
      const slot=loading=new AbortController()
      const deadline=setTimeout(()=>slot.abort(),10000)
      decodeYandex(v,slot.signal).then(sample=>{
        if(slot===loading&&fresh()&&sample&&v.currentSrc===source){
          const channel=sample.getChannelData(0)
          cache=time=>levelsFor(channel,sample.sampleRate,time)
        }
      }).catch(()=>{}).finally(()=>{clearTimeout(deadline);if(slot===loading)loading=null})
    }
    return cache?batch(v,cache):''
  }
  proto.play=track
  return {read,stop,media:()=>fresh()?current:null}
}
// The extension runs only on Yandex Music in Chrome. The page bridge has
// no privileged capabilities. Treat every response as untrusted.
function chromeYandex(){
  let proxy, generation
  function ask(command,time){
    const name='di-yandex-player-29',node=document.createElement('meta')
    node.name=name
    node.dataset.command=command
    node.dataset.source=String(generation)
    if(command==='seek')node.dataset.time=String(time)
    try{
      if(!document.head)return null
      document.head.appendChild(node)
      node.dispatchEvent(new Event(name,{bubbles:true}))
      if(!node.content||node.content==='ready'||node.content.length>256)return null
      return JSON.parse(node.content)
    }catch{return null}finally{node.remove()}
  }
  function media(){
    const state=ask('state')
    if(!Array.isArray(state)||state.length!==10||!Number.isInteger(state[0])||
       ![1,3,7,8].every(k=>Number.isFinite(state[k]))||
       ![4,5,6,9].every(k=>typeof state[k]==='boolean'))return null
    if(!proxy||state[0]!==generation){
      generation=state[0]
      proxy={
        get currentTime(){return this.position},
        set currentTime(value){ask('seek',value)},
        play(){ask('play')},pause(){ask('pause')}
      }
    }
    Object.assign(proxy,{position:state[1],duration:Number.isFinite(state[2])?state[2]:0,playbackRate:state[3],
                         paused:state[4],ended:state[5],muted:state[6],volume:state[7],readyState:state[8],seeking:state[9]})
    return proxy
  }
  function read(id){
    const v=media()
    if(!v||v.__island!==id)return ''
    if(v.paused||v.ended||v.seeking||v.readyState<3)return 'pause'
    const levels=ask('levels')
    if(!Array.isArray(levels)||levels.length!==5||!levels.every(x=>Number.isInteger(x)&&x>=0&&x<=255))return ''
    return JSON.stringify([levels])
  }
  return {media,read,stop(){}}
}
function batch(v,bands){
  if(v.paused||v.ended||v.seeking||v.readyState<3||v.muted||v.volume===0)return 'pause'
  const at=v.currentTime,step=v.playbackRate/30,frames=[]
  for(let i=0;i<10;i++){
    const values=bands(at+i*step)
    if(!values)break
    frames.push(values)
  }
  return frames.length?JSON.stringify(frames):''
}
const src=yandex?(canStream?chromeYandex():yandexSource()):(canStream?chromeVideoSource():youtubeSource())
if(!src)return ''
function detach(){
  if(disposed)return
  disposed=true
  clearInterval(check)
  window.removeEventListener('pagehide',detach)
  src.stop()
  delete window[key]
}
const check=setInterval(()=>{if(!fresh())detach();else src.idle?.()},3000)
window.addEventListener('pagehide',detach)
window[key]={version,refresh(){last=performance.now()},read(id){if(!fresh()){detach();return ''}return src.read(id)},media:src.media,detach}
return 'ready'
})()
