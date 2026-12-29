import test from 'node:test'
import assert from 'node:assert/strict'
import {queue,deliver,retain} from '../lib/tasks.js'

function context(){
  const worker={id:'fcc-a',owner:'bridge',status:'blocked',controls:['retry'],startedAt:'2025-12-31T23:59:00Z',updatedAt:'2026-01-01T00:00:00Z'}
  const tasks=[worker]
  const send=()=>queue(tasks,{op:'retry',id:worker.id,updatedAt:worker.updatedAt}).result
  assert.equal(send(),200)
  const consume={action:'consume',id:worker.id,nonce:worker.command.nonce}
  return {worker,tasks,send,consume}
}

test('one claim, one receipt and no duplicate retry while executing',()=>{
  const {tasks,send,consume}=context()
  assert.equal(send(),409)
  const claim=JSON.parse(JSON.stringify(deliver(tasks,consume).result))
  assert.equal(claim.status,200)
  assert.equal(claim.data.start,tasks[0].startedAt)
  assert.equal(claim.data.state,'blocked')
  assert.equal(deliver(tasks,consume).result.status,409)
  assert.equal(send(),409)
  assert.equal(deliver(tasks,{...consume,action:'receipt',ok:true}).result.status,200)
  assert.equal(tasks[0].receipt.status,'done')
})
test('state changes and revoked permissions invalidate queued commands',()=>{
  for (const delta of [{status:'running'},{controls:[]},{startedAt:'2026-01-02T00:00:00Z'}]){
    const {worker,tasks,consume}=context()
    Object.assign(worker,delta)
    assert.equal(deliver(tasks,consume).result.status,409)
  }
})
test('inbox claims and completion are one-shot, never execute a command',()=>{
  const tasks=queue([],{op:'add',run:'Demo',title:'Review scope'}).value
  const body={action:'take',id:tasks[0].id}
  assert.equal(deliver(tasks,body).result.status,200)
  assert.equal(deliver(tasks,body).result.status,409)
  const finish={...body,action:'finish',note:'Reviewed',status:'done'}
  assert.deepEqual(deliver(tasks,finish).result.events,['done'])
  assert.equal(deliver(tasks,finish).result.status,409)
})

test('a live retry lease survives pruning; late acknowledgements cannot finish its replacement',()=>{
  const {tasks,send,consume}=context()
  deliver(tasks,consume)
  const rows=Array.from({length:450},(_,i)=>({id:'other-'+i,status:'done',updatedAt:'2099-01-01'}))
  assert.ok(retain([...rows,...tasks]).includes(tasks[0]))
  tasks[0].receipt.until=Date.now()-1
  assert.equal(send(),200)
  const replacement={...consume,nonce:tasks[0].command.nonce}
  assert.equal(deliver(tasks,replacement).result.status,200)
  assert.equal(deliver(tasks,{...consume,action:'receipt',ok:true}).result.status,409)
  assert.equal(deliver(tasks,{...replacement,action:'receipt',ok:false}).result.status,200)
  assert.equal(tasks[0].receipt.status,'failed')
})
