import test from 'node:test'
import assert from 'node:assert/strict'
import {randomBytes,createHmac} from 'node:crypto'

process.env.BOARD_SECRET=randomBytes(32).toString('hex')
const {default:handler}=await import('../api/board.js')
const {valid}=await import('../lib/tasks.js')
const host='board.example.org'
async function call(body,role,origin='https://'+host){
  const exp=Math.floor(Date.now()/1000)+3600
  const mac=createHmac('sha256',process.env.BOARD_SECRET).update(role+':'+exp).digest('hex')
  const cookies=role?{'__Host-raj':exp+'.'+mac+'.'+role}:{}
  const req={method:body?'POST':'GET',headers:{host,origin,'content-type':'application/json'},cookies,body}
  const res={setHeader(){},status(code){this.code=code;return this},json(){}}
  await handler(req,res)
  return res.code
}
test('anonymous sessions cannot list or publish',async()=>{
  assert.equal(await call(null),401)
  assert.equal(await call({action:'publish',rows:[]}),401)
})
test('paired viewers never control workers or issue grants',async()=>{
  assert.equal(await call({action:'control',op:'retry',confirm:true},'read'),403)
  assert.equal(await call({action:'approve',control:true},'read'),401)
  assert.equal(await call({action:'consume'},'read'),401)
})
test('control still requires same origin and confirmation',async()=>{
  assert.equal(await call({action:'control',op:'pause'},'control'),403)
  assert.equal(await call({action:'control',op:'pause',confirm:true},'control','https://other.example.org'),403)
})
test('published tasks cannot smuggle a command or approval decision',()=>{
  const task={id:'a',run:'run',title:'work',agent:'agent',status:'running',note:''}
  assert.ok(valid(task))
  for (const bad of [{command:{}},{decision:'approve'},{controls:['exec']},{files:['/home/private']},{costUsd:-1}])
    assert.equal(valid({...task,...bad}),false)
})
