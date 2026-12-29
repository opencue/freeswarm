import { get, put, head, BlobNotFoundError, BlobPreconditionFailedError } from '@vercel/blob'

export async function read(name) {
  const blob = await get(name,{access:'private', useCache:false})
  return blob ? new Response(blob.stream).json() : null
}

// Read the storage revision first. Never apply a stale edit to a newer revision.
export async function change(name, mutate) {
  for (let attempt=0; attempt<4; attempt++) {
    let revision
    try { revision=(await head(name)).etag }
    catch (e) { if (!(e instanceof BlobNotFoundError)) throw e }
    const current=await read(name)
    if (Boolean(current)!==Boolean(revision)) continue
    const {value,result}=mutate(current)
    if (!value) return result
    try {
      await put(name,JSON.stringify(value),{access:'private',contentType:'application/json',
        ...(revision ? {allowOverwrite:true,ifMatch:revision} : {})})
      return result
    } catch (e) {
      if (!(e instanceof BlobPreconditionFailedError) && (revision || attempt)) throw e
    }
  }
  throw Object.assign(new Error('Concurrent update'),{status:409})
}
