import test from 'node:test'
import assert from 'node:assert/strict'
import {queue,deliver} from '../lib/tasks.js'

function context(){
  const worker={id:'fcc-a',owner:'bridge',status:'blocked',controls:['retry'],updatedAt:'2026-01-01T00:00:00Z'}
  const tasks=[worker]
  const send=()=>queue(tasks,{op:'retry',id:worker.id,updatedAt:worker.updatedAt}).result
  assert.equal(send(),200)
  const consume={action:'consume',id:worker.id,nonce:worker.command.nonce}
  return {worker,tasks,send,consume}
}

test('one claim, one receipt and no duplicate retry while executing',()=>{
  const {tasks,send,consume}=context()
  assert.equal(send(),409)
  assert.equal(deliver(tasks,consume).result.status,200)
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
