import webpush from 'web-push'
import {change,read} from './storage.js'

const store='dashboard/devices.json'
export const publicKey=process.env.PUSH_PUBLIC_KEY?.trim()
const privateKey=process.env.PUSH_PRIVATE_KEY?.trim()
const trusted=['fcm.googleapis.com','updates.push.services.mozilla.com','web.push.apple.com']

export async function subscribe(subscription,id,until) {
  if (subscription) {
    if (!privateKey || !publicKey || typeof subscription.endpoint!=='string' || subscription.endpoint.length>2048) return false
    const url=URL.parse(subscription.endpoint)
    if (!url || url.protocol!=='https:' || url.username || url.password || url.port ||
        !trusted.includes(url.hostname) || !['auth','p256dh'].every(k=>/^[\w-]{16,128}$/.test(subscription.keys?.[k]))) return false
  }
  await change(store, current=>{
    const devices=(current||[]).filter(d=>d.id!==id && d.until>Date.now())
    if (subscription) devices.push({id,until,subscription})
    return {value:devices.slice(-20)}
  })
  return true
}

export async function notify(events,origin) {
  if (!events.length || !privateKey || !publicKey) return
  const devices=await read(store)||[]
  const needsHelp=events.some(s=>s!=='done')
  const payload=JSON.stringify({message:needsHelp?'Egy feladat figyelmet kér.':'Egy feladat elkészült.'})
  await Promise.allSettled(devices.filter(d=>d.until>Date.now()).map(async d=>{
    try {
      await webpush.sendNotification(d.subscription,payload,{TTL:600,timeout:3500,
        vapidDetails:{subject:origin,publicKey,privateKey}})
    } catch (e) {
      if ([404,410].includes(e.statusCode)) await subscribe(null,d.id,0)
    }
  }))
}
