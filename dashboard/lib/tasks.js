import {randomUUID} from 'node:crypto'
import {change} from './storage.js'

export const path='dashboard/v1.json'
const text=(s,n)=>typeof s==='string' && s.length<=n && !/[\u0000-\u0008\u000b-\u001f]/.test(s)
const fields=['id','run','agent','title','note','status','pr','repo','startedAt','activityAt','files','project','model',
  'inputTokens','outputTokens','costUsd','baselineUsd','controls','attempts','approval']
const statuses=['queued','running','review','blocked','done','paused']
export function valid(r) {
  return r && typeof r==='object' && Object.keys(r).every(k=>fields.includes(k)) &&
    typeof r.id==='string' && /^[a-z0-9_-]{1,80}$/.test(r.id) && statuses.includes(r.status) &&
    [['run',80],['agent',50],['title',140],['note',240]].every(([k,n])=>text(r[k],n)&&(k==='note'||r[k].trim())) &&
    ['model','project'].every(k=>r[k]==null||text(r[k],90)) &&
    ['activityAt','startedAt'].every(k=>r[k]==null||(text(r[k],32)&&Number.isFinite(Date.parse(r[k])))) &&
    ['costUsd','baselineUsd','inputTokens','outputTokens','attempts'].every(k=>r[k]==null||Number.isFinite(r[k])&&r[k]>=0) &&
    (r.pr==null || Number.isSafeInteger(r.pr)&&r.pr>0) &&
    (r.repo==null || text(r.repo,150)&&/^[\w.-]+\/[\w.-]+$/.test(r.repo)) &&
    (r.files==null||Array.isArray(r.files)&&r.files.length<=50&&r.files.every(f=>text(f,150)&&!f.startsWith('/'))) &&
    (r.controls==null||Array.isArray(r.controls)&&r.controls.length<=4&&r.controls.every(c=>['pause','resume','retry','message'].includes(c))) &&
    (r.approval==null||text(r.approval,160))
}

function transition(old,row) {
  if (row.startedAt && old?.startedAt!==row.startedAt) old=undefined
  const updatedAt=new Date().toISOString()
  const history=old?.history||[{at:old?.updatedAt||row.startedAt||updatedAt,status:old?.status||(row.startedAt&&['done','blocked'].includes(row.status)?'running':row.status)}]
  if (history.at(-1)?.status!==row.status) history.push({at:updatedAt,status:row.status})
  return {...row,startedAt:row.startedAt||old?.startedAt||old?.updatedAt||updatedAt,updatedAt,history:history.slice(-60)}
}

export function publish(rows,owner) {
  if (!Array.isArray(rows)||!rows.length||rows.length>40||!rows.every(valid)) return {status:400}
  if (owner!=='bridge' && rows.some(r=>!r.id.startsWith(owner+'-')||r.controls?.length)) return {status:403}
  return change(path,current=>{
    const tasks=new Map((current||[]).map(t=>[t.id,t]))
    const events=[]
    for (const row of rows) {
      const old=tasks.get(row.id)
      if (old && old.owner!==owner) return {result:{status:403}}
      if (old?.status!==row.status && ['done','blocked'].includes(row.status)) events.push(row.status)
      if (row.approval && row.approval!==old?.approval) events.push('approval')
      const next=transition(old,{...row,owner})
      if (old?.approval && old.approval===row.approval && old.startedAt===next.startedAt) next.decision=old.decision
      if (old?.command && old.command.until>Date.now() && old.status===row.status &&
          old.startedAt===next.startedAt && row.controls?.includes(old.command.op)) next.command=old.command
      if (old?.receipt && old.startedAt===next.startedAt) next.receipt=old.receipt
      tasks.set(row.id,next)
    }
    const value=retain([...tasks.values()])
    return {value,result:{status:200,events}}
  })
}

export function retain(rows) {
    let history=0, pinned=0
    return rows.sort((a,b)=>b.updatedAt.localeCompare(a.updatedAt))
      .filter(t=>(t.receipt?.status==='accepted'&&t.receipt.until>Date.now())||
        (t.status==='blocked'&&!t.id.startsWith('fcc-'))||t.command?.until>Date.now()||['queued','running','paused','review'].includes(t.status)||(t.pr&&++pinned<=100)||
        ++history<=400)
}

// What a page gets of a task. `op` says which command `pending` and `receipt` are about.
export function shown({owner,command,receipt,...task}) {
  return {...task,pending:command?.until>Date.now() || (receipt?.status==='accepted' && receipt.until>Date.now()),
    receipt:receipt?.status,op:command?.op??receipt?.op}
}

// A mobile session may queue work or decisions, but can never supply shell commands.
export function control(body) {
  return change(path,current=>queue(current,body))
}

export function queue(current,body) {
    const tasks=current||[]
    const {id,op,message,updatedAt}=body
    if (op==='add') {
      const row={id:'inbox-'+randomUUID(),run:body.run,title:body.title,note:'Helyi átvételre vár.',agent:'Beérkező',status:'queued'}
      if (!valid(row)||tasks.filter(t=>t.owner==='inbox'&&t.status==='queued').length>=40) return {result:400}
      return {value:[transition(null,{...row,owner:'inbox'}),...tasks],result:200}
    }
    const task=tasks.find(t=>t.id===id)
    if (!task || task.updatedAt!==updatedAt) return {result:409}
    if (['approve','reject'].includes(op) && task.approval && !task.decision) {
      task.decision=op
    } else if (['pause','resume','message','retry'].includes(op)&&task.owner==='bridge'&&task.id.startsWith('fcc-')&&task.controls?.includes(op)) {
      if (task.command?.until>Date.now() || (task.receipt?.status==='accepted' && task.receipt.until>Date.now())) return {result:409}
      if (op==='message' && (!text(message,240)||!message.trim())) return {result:400}
      task.command={nonce:randomUUID(),op,state:task.status,start:task.startedAt,until:Date.now()+90000,...(op==='message'?{message}:{})}
      delete task.receipt
    } else return {result:403}
    task.updatedAt=new Date().toISOString()
    return {value:tasks,result:200}
}

export function bridge(body) {
  return change(path,current=>deliver(current,body))
}

export function deliver(current,body) {
    const tasks=current||[]
    const task=tasks.find(t=>t.id===body.id)
    if (!task) return {result:{status:404}}
    if (body.action==='take' && task.owner==='inbox' && task.status==='queued') {
      Object.assign(task,transition(task,{...task,owner:'bridge',status:'running',note:'Átvéve a helyi gépen.'}))
      return {value:tasks,result:{status:200,data:{title:task.title,run:task.run}}}
    }
    if (body.action==='finish' && task.status==='running' && task.id.startsWith('inbox-') && task.owner==='bridge' &&
        ['done','blocked'].includes(body.status) && text(body.note,240)) {
      Object.assign(task,transition(task,{...task,status:body.status,note:body.note}))
      return {value:tasks,result:{status:200,events:[body.status]}}
    }
    if (body.action==='receipt' && task.receipt && task.receipt.nonce===body.nonce && task.receipt.status==='accepted') {
      task.receipt.status=body.ok===true?'done':'failed'
      return {value:tasks,result:{status:200}}
    }
    const cmd=task.command
    if (body.action!=='consume'||!cmd||cmd.nonce!==body.nonce||cmd.state!==task.status||cmd.start!==task.startedAt||cmd.until<=Date.now()||!task.controls?.includes(cmd.op)) return {result:{status:409}}
    delete task.command
    task.receipt={nonce:cmd.nonce,op:cmd.op,status:'accepted',until:Date.now()+90000}
    return {value:tasks,result:{status:200,data:cmd}}
}
