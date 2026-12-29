import {put} from '@vercel/blob'
import {randomBytes,createHash,createHmac,timingSafeEqual} from 'node:crypto'
import QRCode from 'qrcode'
import {change,read} from '../lib/storage.js'
import {bridge,control,path,publish} from '../lib/tasks.js'
import {publicKey,subscribe,notify} from '../lib/notifications.js'

const key = process.env.BOARD_SECRET?.trim()
const cookie = '__Host-raj'
// Per-instance burst protection before unauthenticated storage reads.
const attempts = new Map()
function allowPair(req) {
  const ip = req.headers['x-real-ip'] || req.socket.remoteAddress
  const now = Date.now()
  if (attempts.size > 2000) {
    for (const [k,v] of attempts) if (v.until < now) attempts.delete(k)
    if (attempts.size > 2000) return false
  }
  const bucket = attempts.get(ip)
  if (bucket && bucket.until > now) return ++bucket.count <= 30
  attempts.set(ip,{count:1,until:now+60000})
  return true
}
const hex = /^[0-9a-f]{64}$/
const sign = text => createHmac('sha256', key).update(text).digest('hex')
const equal = (value, expected) => hex.test(value) && timingSafeEqual(Buffer.from(value), Buffer.from(expected))
const seconds = () => Math.floor(Date.now()/1000)

export function issueGrant(hash,role) {
  const until=seconds()+180
  return {until,role,proof:sign(`grant:${hash}:${role}:${until}`)}
}
export function validGrant(hash,grant) {
  if (!grant || grant.used || !Number.isSafeInteger(grant.until) || grant.until<=seconds()) return false
  if (grant.role!=='read' && grant.role!=='control') return false
  return typeof grant.proof==='string' && equal(grant.proof,sign(`grant:${hash}:${grant.role}:${grant.until}`))
}

const digest=s=>createHash('sha256').update(s).digest('hex')
const setSession=(res,ttl,role='read')=>{
  const end=seconds()+ttl
  const nonce=randomBytes(16).toString('hex')
  res.setHeader('Set-Cookie',cookie+'='+end+'.'+sign(role+':'+end+':'+nonce)+'.'+role+'.'+nonce+'; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age='+ttl)
}

export default async function handler(req,res) {
  res.setHeader('Cache-Control','private, no-store')
  const respond = (status,data={})=>res.status(status).json(data)
  if (!key || !hex.test(key)) return respond(503)
  const post = req.method==='POST'
  if (!post && req.method!=='GET') return respond(405)
  if (post && req.headers['content-type']?.split(';')[0]!=='application/json') return respond(415)
  if (req.headers.origin && req.headers.origin!=='https://'+req.headers.host) return respond(403)
  const {action,verifier,code,rows} = post ? req.body ?? {} : {}
  if (post && (!req.body || typeof req.body!=='object' || Array.isArray(req.body))) return respond(400)
  const token = req.headers.authorization?.match(/^Bearer (bridge|[a-f0-9]{24})\.(\d{10})\.([a-f0-9]{64})$/)
  const owner = token && Math.abs(seconds()-Number(token[2]))<=90 &&
    equal(token[3],sign(token[1]+':'+token[2])) ? token[1] : null
  const [expires,mac='',role='read',nonce='']=(req.cookies?.[cookie]??'').split('.')
  const viewer=['read','control'].includes(role)&&Number(expires)>seconds()&&equal(mac,sign(role+':'+expires+(nonce?':'+nonce:'')))
  const controller=viewer&&role==='control'
  const origin='https://'+req.headers.host
  try {
    if (!post) {
      if (!owner&&!viewer) return respond(401)
      const board=await read(path)||[]
      const tasks=board.map(({owner:source,command,receipt,...task})=>({
        ...task,pending:command?.until>Date.now() || (receipt?.status==='accepted' && receipt.until>Date.now()),receipt:receipt?.status,
        ...(owner==='bridge'&&command?.until>Date.now()?{nonce:command.nonce}:{})
      }))
      return respond(200,{tasks,controller,publicKey})
    }
    if (action==='logout') {
      if (viewer && publicKey) await subscribe(null,digest(mac),0).catch(()=>{})
      setSession(res,0)
      return respond(200)
    }
    if (action==='pair') {
      if (typeof verifier!=='string'||!hex.test(verifier)) return respond(400)
      if (!allowPair(req)) return respond(429)
      const grant=await change('pair/'+digest(verifier)+'.json',current=>{
        if (!validGrant(digest(verifier),current)) return {result:null}
        return {value:{used:true},result:current}
      })
      if (!grant) return respond(401)
      const elevated=grant.role==='control'
      setSession(res,elevated?28800:30*86400,elevated?'control':'read')
      return respond(200)
    }
    if (action==='subscribe' && viewer && req.headers.origin===origin) {
      return respond(await subscribe(req.body.subscription,digest(mac),Number(expires)*1000)?200:400)
    }
    if (action==='control') {
      if (!controller || req.headers.origin!==origin || req.body.confirm!==true) return respond(403)
      return respond(await control(req.body))
    }
    if (!owner) return respond(401)
    if (owner==='bridge') {
      if (action==='approve'||action==='qr') {
        const invite=action==='qr'?randomBytes(32).toString('hex'):null
        const hash=invite?digest(invite):code
        if (typeof hash!=='string'||!hex.test(hash)) return respond(400)
        const level=!invite&&req.body.control===true?'control':'read'
        await put('pair/'+hash+'.json',JSON.stringify(issueGrant(hash,level)),{access:'private',allowOverwrite:true})
        return respond(200,invite?{qr:await QRCode.toString(origin+'/#invite='+invite,{type:'terminal',small:true})}:{})
      }
      if (['consume','receipt','take','finish'].includes(action)) {
        const result=await bridge(req.body)
        if (result.events) await notify(result.events,origin).catch(()=>console.error("Push delivery failed"))
        return respond(result.status,result.data)
      }
    }
    if (action!=='publish') return respond(400)
    const result=await publish(rows,owner)
    if (result.events?.length) await notify(result.events,origin).catch(()=>console.error('Push delivery failed'))
    return respond(result.status)
  } catch (error) {
    console.error('Board request failed',error.name)
    return respond(error.status===409?409:503)
  }
}
