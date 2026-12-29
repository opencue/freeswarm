import {analyze} from './insights.js'

const el=(tag,label='',css='')=>{
  const n=document.createElement(tag)
  n.textContent=label
  n.className=css
  return n
}
const stamp=t=>new Date(t).toLocaleString('hu-HU',{month:'short',day:'numeric',hour:'2-digit',minute:'2-digit',second:'2-digit'})
const events=t=>t.history?.length?t.history:[{at:t.updatedAt,status:t.status}]
const duration=ms=>ms==null?'—':ms<60000?Math.round(ms/1000)+' mp':Math.round(ms/60000)+' perc'
const number=n=>n==null?'—':n.toLocaleString('hu-HU',{maximumFractionDigits:4})
let timer
let replayAt=null
let activeRun
function badge(key,states) { return el('span',states[key][0],'status '+key) }

export function report(mode,tasks,states) {
  const root=document.getElementById('report')
  const flags=document.getElementById('flags')
  const {stalled,conflicts,agents,inputTokens,outputTokens,costUsd,savingsUsd}=analyze(tasks)

  flags.replaceChildren()
  for (const t of tasks.filter(t=>stalled.includes(t.id))) flags.append(el('span',t.agent+' · 10 perce nincs új aktivitás'))
  for (const c of conflicts) flags.append(el('span',c.file+' · '+c.ids.length+' ügynök dolgozik rajta'))
  const resume=tasks.length && mode==='replay' && Boolean(timer) && activeRun===tasks[0].run
  clearTimeout(timer)
  timer=null
  root.replaceChildren()
  if (mode!=='replay'||activeRun!==tasks[0]?.run) replayAt=null
  activeRun=tasks[0]?.run
  if (mode==='tasks'||!tasks.length) return
  const chart=el('div','','chart')
  root.append(chart)
  if (mode==='graph') {
    chart.append(el('h2','Kapcsolatok'),el('p','Ügynök → feladat → állapot. A közös fájlok a feladat alatt látszanak.','mono'))
    for (const t of tasks) {
      const row=el('div','','graphline')
      const detail=el('div',t.title)
      if (t.files?.length) detail.append(el('small',t.files.join(' · '),'files'))
      row.append(el('b',t.agent),el('span','','edge '+t.status),detail,badge(t.status,states))
      chart.append(row)
    }
  } else if (mode==='timeline') {
    const start=Math.min(...tasks.map(t=>Date.parse(events(t)[0].at)))
    const end=Math.max(start+1000,...tasks.map(t=>['running','queued','paused','review'].includes(t.status)?Date.now():Date.parse(t.updatedAt)))
    chart.append(el('h2','Idővonal'),el('p',stamp(start)+' → '+stamp(end),'mono'))
    for (const t of tasks) {
      const line=el('div','','spark')
      const track=el('div','','track')
      const history=events(t)
      for (const [i,e] of history.entries()) {
        const a=Date.parse(e.at)
        const b=history[i+1]?Date.parse(history[i+1].at):['done','blocked'].includes(t.status)?Date.parse(t.updatedAt):end
        const part=el('i','',e.status)
        part.title=t.title+' · '+states[e.status][0]+' · '+stamp(a)+' – '+stamp(b)
        part.style.left=Math.min(99.5,100*(a-start)/(end-start))+'%'
        part.style.width=Math.max(0,100*(b-a)/(end-start))+'%'
        track.append(part)
      }
      line.append(el('span',t.agent+' · '+states[t.status][0]),track)
      chart.append(line)
    }
  } else if (mode==='replay') {
    const frames=tasks.flatMap(t=>events(t).map(e=>({...e,t}))).sort((a,b)=>Date.parse(a.at)-Date.parse(b.at))
    const slider=el('input')
    slider.type='range'
    slider.setAttribute('aria-label','Korábbi esemény')
    slider.min=0
    slider.max=frames.length-1
    slider.value=replayAt??frames.length-1
    const caption=el('p','','mono')
    const list=el('div')
    const play=el('button','Lejátszás')
    let playing=false
    function paint() {
      const index=Number(slider.value)
      const frame=frames[index]
      const rows=new Map()
      for (const e of frames.slice(0,index+1)) rows.set(e.t.id,e)
      caption.textContent=stamp(frame.at)+' · '+(index+1)+' / '+frames.length+' esemény'
      list.replaceChildren()
      for (const {t,status} of rows.values()) {
        const row=el('div','','agentLine')
        row.append(el('span',t.agent+' · '+t.title),badge(status,states))
        list.append(row)
      }
    }
    function stop() { clearTimeout(timer);timer=null;playing=false;play.textContent='Lejátszás' }
    function step() {
      paint()
      replayAt=Number(slider.value)
      if (replayAt===frames.length-1) return stop()
      timer=setTimeout(()=>{slider.value=replayAt+1;step()},950)
    }
    slider.oninput=()=>{stop();replayAt=Number(slider.value);paint()}
    play.onclick=()=>{
      if (playing) return stop()
      if (Number(slider.value)===frames.length-1) slider.value=0
      playing=true
      play.textContent='Szünet'
      step()
    }
    chart.append(el('h2','Visszajátszás'),caption,slider,play,list)
    paint()
    if(resume && Number(slider.value)<frames.length-1) play.click()
  } else {
    chart.append(el('h2','Futásösszegzés'))
    const n=s=>tasks.filter(t=>t.status===s).length
    chart.append(el('p',tasks.length+' feladatból '+n('done')+' elkészült, '+n('running')+' fut, '+n('review')+' ellenőrzésre vár, '+n('blocked')+' elakadt.'))
    for (const t of tasks.filter(t=>['blocked','review'].includes(t.status))) chart.append(el('p',t.agent+': '+t.note))
    const tiles=el('div','','stats')
    for (const [name,val] of [['Bemeneti token',inputTokens],['Kimeneti token',outputTokens],['Költség · USD',costUsd],['Becsült különbség · USD',savingsUsd]]) {
      const tile=el('div',name,'tile')
      tile.append(el('b',number(val)))
      tiles.append(tile)
    }
    chart.append(tiles,el('p','Csak a jelentett értékek. A „—” hiányzó adat. A különbség a beállított referenciaárhoz viszonyít, nem számlázási adat.','mono'))
    for (const a of agents) {
      const row=el('div','','agentLine')
      row.append(el('b',a.agent),el('span',a.done+'/'+a.total+' kész · '+a.blocked+' elakadt · átlag: '+duration(a.avgMs)))
      chart.append(row)
    }
  }
}
