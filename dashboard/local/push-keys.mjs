import {generateKeyPairSync} from 'node:crypto'
import {execFileSync} from 'node:child_process'
const {privateKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'})
const {x,y,d}=privateKey.export({format:'jwk'})
const pub=Buffer.concat([Buffer.of(4),Buffer.from(x,'base64url'),Buffer.from(y,'base64url')]).toString('base64url')
for (const [name,input] of [['PUSH_PUBLIC_KEY',pub],['PUSH_PRIVATE_KEY',d]]) {
  execFileSync('vercel',['env','add',name,'production','--sensitive','--yes'],{input,stdio:['pipe','ignore','inherit']})
}
