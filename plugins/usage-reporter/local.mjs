import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import {createHash} from 'node:crypto'
import {createInterface} from 'node:readline'
import {pathToFileURL} from 'node:url'
const date=ms=>new Date(ms+28800000).toISOString().slice(0,10)
async function* lines(f){
 const file=fs.createReadStream(f)
 try{yield* createInterface({input:file,crlfDelay:Infinity})}finally{file.destroy()}
}
export async function scan(root,thread,pin,now=Date.now()){
 const cutoff=date(now-30*86400000),end=date(now)
 const files=[]
 for(const name of ['sessions','archived_sessions']){
  const folder=path.join(root,name)
  if(!fs.existsSync(folder))continue
  for(const entry of fs.readdirSync(folder,{recursive:true,withFileTypes:true})){
   if(!entry.isFile()||!entry.name.endsWith('.jsonl'))continue
   const file=path.join(entry.parentPath,entry.name)
   if(fs.statSync(file).mtimeMs<now-31*86400000&&!entry.name.includes(thread||'!'))continue
   for await(const line of lines(file)){
    const e=JSON.parse(line),m=e.payload
    if(e.type==='session_meta'&&m.account_scoped===true&&m.creator_user_id&&m.creator_account_id&&m.model_provider==='openai'&&m.id){
     const identity=createHash('sha256').update(JSON.stringify([m.creator_user_id,m.creator_account_id])).digest('hex')
     files.push({file,identity,id:m.id,start:Date.parse(m.timestamp),fork:!!m.forked_from_id})
    }
    break
   }
  }
 }
 const anchor=files.find(f=>f.id===thread)?.identity
 if(!pin&&!anchor||pin&&anchor&&pin!==anchor)return {state:'unverified',local:[]}
 const identity=pin||anchor,totals=new Map(),seen=new Set()
 for(const f of files){
  if(f.identity!==identity)continue
  let high=0
  for await(const line of lines(f.file)){
   if(!line.slice(0,180).includes('"token_count"'))continue
   let e
   try{e=JSON.parse(line)}catch{continue}
   if(e.type!=='event_msg'||e.payload?.type!=='token_count')continue
   const info=e.payload.info,a=info?.total_token_usage?.total_tokens,last=info?.last_token_usage
   const ms=Date.parse(e.timestamp)
   if(!Number.isSafeInteger(a)||a<=high||!Number.isFinite(ms))continue
   high=a
   if(!last||f.fork&&(!Number.isFinite(f.start)||ms<f.start))continue
   const d=date(ms),key=f.id+'|'+a
   if(d<cutoff||d>end||seen.has(key))continue
   const {input_tokens:i,output_tokens:o,cached_input_tokens:c=0,total_tokens:n}=last
   if(![i,o,c,n].every(x=>Number.isSafeInteger(x)&&x>=0)||c>i||i+o!==n||!n)continue
   seen.add(key)
   const bucket=totals.get(d)||{d,n:0,i:0,o:0,c:0}
   bucket.n+=n;bucket.i+=i;bucket.o+=o;bucket.c+=c
   totals.set(d,bucket)
  }
 }
 return {state:'ok',identity,local:[...totals.values()].sort((a,b)=>a.d.localeCompare(b.d))}
}
if(import.meta.url===pathToFileURL(process.argv[1]).href){
 try{console.log(JSON.stringify(await scan(process.env.CODEX_HOME||path.join(os.homedir(),'.codex'),process.env.METER_THREAD,process.env.METER_PIN)))}
 catch{console.log(JSON.stringify({state:'local-error',local:[]}))}
}
