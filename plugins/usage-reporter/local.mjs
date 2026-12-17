import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import * as zlib from 'node:zlib'
import {createHash} from 'node:crypto'
import {createInterface} from 'node:readline'
import {pathToFileURL} from 'node:url'

const day=ms=>new Date(ms+28800000).toISOString().slice(0,10)
const count=n=>Number.isSafeInteger(n)&&n>=0
const nonempty=s=>typeof s==='string'&&s.trim().length>0
const fingerprint=m=>m?.account_scoped===true&&nonempty(m.creator_user_id)&&nonempty(m.creator_account_id)
 ?createHash('sha256').update(JSON.stringify([m.creator_user_id,m.creator_account_id])).digest('hex'):null
const numberKey=u=>u&&[u.i,u.c,u.o].join('/')
function usage(u){
 const i=u?.input_tokens,o=u?.output_tokens,c=u?.cached_input_tokens??0,n=u?.total_tokens??(i+o)
 // Cached input and reasoning output are already included. A context-window
 // placeholder can have a total but no measured input or output.
 if(![i,o,c,n].every(count)||i+o!==n||c>i)return null
 return {i,o,c,n}
}
function delta(a,b){
 if(!a||!b)return null
 return usage({input_tokens:a.i-b.i,output_tokens:a.o-b.o,cached_input_tokens:a.c-b.c})
}
async function* lines(entry){
 // Do not chase a live file as it grows during the scan.
 const source=fs.createReadStream(entry.file,{end:entry.bytes-1})
 const input=entry.compressed?source.pipe(zlib.createZstdDecompress()):source
 if(entry.compressed)source.on('error',err=>input.destroy(err))
 try{yield* createInterface({input,crlfDelay:Infinity})}
 finally{input.destroy();source.destroy()}
}
function files(root,thread,now,issues,includeHistory=false){
 const out=new Map()
 // Same relative path: sessions wins over archived_sessions; prefer plain
 // to compressed within one directory. Response dedupe handles other copies.
 for(const folder of ['sessions','archived_sessions']){
  const base=path.join(root,folder)
  if(!fs.existsSync(base))continue
  let all
  try{all=fs.readdirSync(base,{recursive:true,withFileTypes:true})}catch{issues.read=true;continue}
  for(const entry of all){
   if(!entry.isFile()||!entry.name.match(/\.jsonl(?:\.zst)?$/))continue
   try{
    const file=path.join(entry.parentPath,entry.name),stat=fs.statSync(file)
    const headerOnly=stat.mtimeMs<now-31*86400000&&!entry.name.includes(thread||'!')
    if(!stat.size||headerOnly&&!includeHistory)continue
    const rel=path.relative(base,file).replace(/\.zst$/,''),compressed=file.endsWith('.zst')
    const prev=out.get(rel)
    if(prev&&(prev.folder!==folder||!prev.compressed))continue
    if(compressed&&typeof zlib.createZstdDecompress!=='function'){issues.read=true;continue}
    out.set(rel,{file,folder,compressed,bytes:stat.size,headerOnly})
   }catch{issues.read=true}
  }
 }
 return [...out.values()]
}
async function header(entry){
 for await(const line of lines(entry)){
  const e=JSON.parse(line.replace(/^\uFEFF/,''))
  if(e.type!=='session_meta'||!nonempty(e.payload?.id))break
  const m=e.payload
  return {entry,id:m.id,identity:fingerprint(m),created:Date.parse(m.timestamp)}
 }
 throw Error('Missing rollout header')
}

// Retain only numeric usage, ownership and mirror-matching evidence. Raw
// identifiers stay inside this process. Categorize only after verifying the
// owner. Never expose a custom provider name, endpoint or model identifier.
const category=p=>p==='openai'?'O':p==='custom'?'C':nonempty(p)?'X':'U'
async function readPage(page,from,to,issues,sourceSince,now){
 let m,provider,owner,head,proof,child,boundary,start,physical=0,segment=0,turn='',prev=null
 const records=[],events=[],compactions=new Map()
 const pageInfo={records,events,compactions,official:false}
 for await(const raw of lines(page.entry)){
  const line=raw.replace(/^\uFEFF/,'')
  if(physical++===0){
   const h=JSON.parse(line)
   m=h.payload
   if(h.type!=='session_meta'||m?.id!==page.id||fingerprint(m)!==page.identity)throw Error('Rollout changed')
   // The fork cutoff names a parent's prefix. Only the subagent's own
   // start ordinal is an authoritative boundary in this file.
   boundary=m.subagent_history_start_ordinal
   child=!!(m.forked_from_id||m.parent_thread_id||m.source?.subagent||count(boundary))
   provider=m.model_provider
   head=category(provider)
   proof=head==='U'?'U':'H'
   owner=!child
   start=Date.parse(m.timestamp)
   pageInfo.official=provider==='openai'&&owner
   continue
  }
  if(!/"(?:token_usage_record|token_count|compacted|thread_settings_applied|task_started|session_meta)"/.test(line))continue
  let e
  try{e=JSON.parse(line)}catch{issues.read=true;continue}
  if(!e||typeof e!=='object')continue
  const p=e.payload
  const type=e.type==='event_msg'?p?.type:e.type
  if(!p)continue
  if(type==='session_meta'){
   // A second header may belong to a replay or to a different account.
   if(p.id!==m.id||fingerprint(p)!==page.identity)throw Error('Mixed headers')
   continue
  }
  const ms=Date.parse(e.timestamp)
  const d=Number.isFinite(ms)?day(ms):null
  const inWindow=d&&d>=from&&d<=to&&ms<=now
  const inherited=count(boundary)&&count(e.ordinal)&&e.ordinal<boundary
  if(inherited)continue
  if(count(boundary)&&count(e.ordinal)&&e.ordinal>=boundary&&child&&!owner&&segment===0){
   owner=true;prev=null
   if(provider==='openai')pageInfo.official=true
  }
  if(type==='thread_settings_applied'){
   const wasOwned=owner,previousProvider=provider
   const own=p.thread_id===m.id
   owner=own||(!child&&!p.thread_id)
   const route=p.thread_settings?.model_provider_id
   // Only an explicitly owned settings event may override a custom header.
   provider=own?route:(owner&&provider==='openai'&&route==='openai'?'openai':null)
   // Never use a counter from a different provider or a parent as a baseline.
   proof=!nonempty(provider)?'U':own?'S':head==='O'?'H':'U'
   if(previousProvider!==provider||wasOwned!==owner)prev=null
   if(owner&&provider==='openai')pageInfo.official=true
   segment++
   continue
  }
  if(type==='task_started'){turn=p.turn_id||'';continue}
  if(type==='compacted'){
   if(nonempty(p.compaction_response_id))compactions.set(p.compaction_response_id,physical)
   continue
  }
  if(type!=='token_count'&&type!=='token_usage_record')continue
  if(!d){
   issues.read=true
   if(type==='token_count'){
    const total=p.info?.total_token_usage
    prev=count(total?.total_tokens)?{n:total.total_tokens,full:usage(total)}:null
   }
   continue
  }
  if(child&&Number.isFinite(start)&&ms<start)continue
  if(type==='token_usage_record'){
   // Copied responses keep the parent's thread ID, including in a subagent.
   if(p.thread_id!==m.id){
    if(inWindow&&!child)issues.days.add(d)
    owner=false;prev=null;continue
   }
   if(!owner)prev=null
   owner=true
   if(provider==='openai')pageInfo.official=true
   const u=usage(p.usage)
   if(!inWindow)continue
   if(provider!=='openai'&&!(sourceSince&&ms>=sourceSince)){issues.days.add(d);continue}
   if(!nonempty(p.response_id)||!u?.n){issues.days.add(d);continue}
   // Distinct gateways can reuse an ID. Copies of the same thread must
   // still deduplicate across live and archived files.
   const responseKey=sourceSince?JSON.stringify([m.id,category(provider),p.response_id]):p.response_id
   records.push({d,ms,head,responseKey,route:category(provider),proof,basis:'R',idx:physical,turn:p.turn_id||turn,segment,id:p.response_id,u,
    total:p.thread_token_usage?.total_tokens})
   continue
  }
  const info=p.info
  if(!info)continue // A rate-limit-only event has no usage.
  const total=info.total_token_usage,n=total?.total_tokens,full=usage(total)
  const prior=prev
  prev=count(n)?{n,full,ms}:null
  if(!inWindow)continue
  if(!owner||provider!=='openai'&&!(sourceSince&&ms>=sourceSince)){issues.days.add(d);continue}
  if(prior&&prior.n===n&&numberKey(prior.full)===numberKey(full))continue
  const last=usage(info.last_token_usage)
  // Never count an opening lifetime counter as this page's first request.
  // Start a new baseline on rollback. Ledger entries can survive a reset.
  if(info.last_token_usage!=null&&!last){issues.days.add(d);continue}
  const u=last?.n?last:info.last_token_usage==null&&prior&&n>prior.n?delta(full,prior.full):null
  if(!u?.n){
   if(n>0&&n!==prior?.n)issues.days.add(d)
   continue
  }
  const key=JSON.stringify([m.id,sourceSince?category(provider):'',ms,n,numberKey(u)])
  events.push({d,ms,head,route:category(provider),proof,basis:last?.n?'L':'D',start:last?.n?ms:(prior?.ms??0),idx:physical,segment,turn,u,total:n,key})
 }
 return pageInfo
}

// Match each token_count at most once. The newest ledger is the canonical
// source, but older pages may contain only incremental/cumulative snapshots.
function reconcile(page,seen,mirrors,fallback,add,issues){
 const {records,events,compactions}=page
 const byUsage=new Map(),byTotal=new Map()
 const index=(map,key,item)=>{
  if(!map.has(key))map.set(key,[])
  map.get(key).push(item)
 }
 for(const e of events){
  index(byUsage,numberKey(e.u),e)
  if(count(e.total))index(byTotal,e.total,e)
 }
 // Give normal requests first choice of their mirrors. Two different
 // responses can have exactly the same input/output triple.
 const ordered=records.slice().sort((a,b)=>Number(compactions.has(a.id))-Number(compactions.has(b.id)))
 for(const r of ordered){
  const marker=compactions.get(r.id)
  const candidates=[...(byUsage.get(numberKey(r.u))||[]),...(byTotal.get(r.total)||[])]
  let match=null,distance=Infinity
  for(const e of candidates){
   if(e.matched||r.segment!==e.segment)continue
   const sameCount=count(r.total)&&r.total>0&&r.total===e.total
   const sameTurn=!!r.turn&&!!e.turn&&r.turn===e.turn
   const sameUsage=numberKey(r.u)===numberKey(e.u)
   if(r.turn&&e.turn&&!sameTurn&&!sameCount)continue
   // Long responses can be logged well before the matching snapshot.
   // A strong turn ID or adjacent evidence is more useful than elapsed time.
   const adjacent=Math.abs(e.idx-r.idx)<=8
   if(!sameCount&&!(sameUsage&&(r.ms===e.ms||adjacent||sameTurn)))continue
   // A standalone compaction must not swallow a later unrelated snapshot
   // with coincidentally equal token counts.
   if(marker>r.idx&&!sameCount&&(e.idx<=r.idx||e.idx>=marker))continue
   const score=Math.abs(e.idx-r.idx)+(sameUsage?0:1000)+(sameCount?0:100)
   if(score<distance){match=e;distance=score}
  }
  if(match){match.matched=true;mirrors.add(match.key);r.start=Math.min(match.start,match.ms,r.ms)}
  const old=seen.get(r.responseKey)
  if(old){
   if(numberKey(old.u)!==numberKey(r.u)){issues.days.add(r.d);issues.days.add(old.d)}
   continue
  }
  seen.set(r.responseKey,r)
  add(r)
 }
 for(const e of events)if(!e.matched&&!fallback.has(e.key))fallback.set(e.key,e)
}

export async function scan(root,thread,pin,now=Date.now(),boundAt=0,previousPin='',groupSince=0,sourceSince=0){
 const from=day(now-30*86400000),to=day(now)
 const issues={read:false,days:new Set()}
 const none=state=>({state,local:[]})
 // Only a thread created under the replacement binding can establish
 // a new pin. A resumed conversation can still have the old creator.
 if(!count(boundAt)||boundAt>now||pin&&pin===previousPin)return none('unverified')
 // Codex retains the original creator across rollouts, including new files
 // after a rebind. Only a verified replacement may inherit a pre-existing
 // conversation, never a new conversation started on the retired account.
 const resume=!!pin&&boundAt>0&&sourceSince>0&&/^[a-f0-9]{64}$/.test(previousPin)
 const pages=[],anchors=new Set(),continued=new Set()
 for(const entry of files(root,thread,now,issues,resume)){
  try{
   const page=await header(entry)
   if(resume&&page.identity===previousPin&&page.created>0&&page.created<boundAt)continued.add(page.id)
   if(entry.headerOnly)continue
   if(page.id===thread&&page.identity){
    if(page.identity===previousPin||!pin&&boundAt&&!(page.created>=boundAt&&page.created<=now))return none('unverified')
    anchors.add(page.identity)
   }
   pages.push(page)
  }catch{if(!entry.headerOnly)issues.read=true}
 }
 const anchor=anchors.values().next().value
 if(anchors.size>1||pin&&anchor&&pin!==anchor)return none('unverified')
 const identity=pin||anchor
 if(!identity)return none(issues.read?'local-error':'unverified')
 const seen=new Map(),mirrors=new Set(),fallback=new Map(),totals=new Map()
 const allowGroups=count(groupSince)&&groupSince>0&&groupSince<=now
 // The original opt-in covers OpenAI evidence only. A distinct grant is
 // required for every other category, even for a previously enrolled user.
 if(sourceSince&&(!count(sourceSince)||!allowGroups||sourceSince>groupSince))return none('unverified')
 const floor=sourceSince?Math.max(sourceSince,boundAt):0
 const add=({d,u,ms,start=ms,head,route,proof,basis,continuedFrom})=>{
  const cutoff=continuedFrom||boundAt
  if(cutoff&&(!Number.isFinite(start)||ms<cutoff||start<cutoff))return
  const grouped=allowGroups&&proof&&ms<=now&&ms>=(floor||groupSince)&&start>=(floor||groupSince)
  if(route!=='O'&&(!floor||!grouped)){issues.days.add(d);return}
  const row=totals.get(d)||{d,n:0,i:0,o:0,c:0}
  for(const key of ['n','i','o','c'])row[key]+=u[key]
  if(grouped){
   // Group only after reconciliation, never emit a path or an event key.
   row.b??=[]
   let g=row.b.find(x=>x[0]===head&&x[1]===route&&x[2]===proof&&x[3]===basis)
   if(!g){g=[head,route,proof,basis,0,0,0,0];row.b.push(g)}
   g[4]++;g[5]+=u.i;g[6]+=u.o;g[7]+=u.c
  }
  totals.set(d,row)
 }
 let verifiedAnchor=false,eligible=false,ambiguous=false
 for(const page of pages){
  if(!page.identity){ambiguous=true;continue}
  const carried=page.identity===previousPin&&continued.has(page.id)
  if(page.identity!==identity&&!carried)continue
  try{
   const data=await readPage(page,from,to,issues,floor,now)
   // Keep the earlier records for mirror matching and cumulative baselines.
   // Enforce the cutoff on individual requests and deferred fallbacks alike.
   if(carried){
    for(const item of data.records)item.continuedFrom=floor
    for(const item of data.events)item.continuedFrom=floor
   }
   if(data.official||floor&&(data.records.length||data.events.length)){
    eligible=true
    if(page.id===thread)verifiedAnchor=true
   }
   reconcile(data,seen,mirrors,fallback,add,issues)
  }catch{issues.read=true}
 }
 if(!pin&&!verifiedAnchor)return none(issues.read?'local-error':'unverified')
 for(const e of fallback.values())if(!mirrors.has(e.key))add(e)
 const local=[...totals.values()].sort((a,b)=>a.d.localeCompare(b.d))
 if(local.some(r=>![r.n,r.i,r.o,r.c].every(count)))return none('local-error')
 if(!local.length){
  if(issues.read)return none('local-error')
  if(!eligible||issues.days.size||ambiguous)return none('unverified')
  return {state:'empty',identity,local}
 }
 const state=issues.read||ambiguous||issues.days.size?'partial':'ok'
 return {state,identity,local}
}

if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
 try{
  const root=process.env.CODEX_HOME||path.join(os.homedir(),'.codex')
  // Scheduled runs have no trusted ambient conversation. Fail closed without a verified pin.
  if(!/^[a-f0-9]{64}$/.test(process.env.METER_PIN||''))console.log(JSON.stringify({state:'unverified',local:[]}))
  else console.log(JSON.stringify(await scan(root,'',process.env.METER_PIN,Number(process.env.METER_SCAN_AT)||Date.now(),Number(process.env.METER_BOUND_AT||0),process.env.METER_PREVIOUS_PIN,Number(process.env.METER_GROUP_SINCE||0),Number(process.env.METER_SOURCE_SINCE||0))))
 }catch{console.log(JSON.stringify({state:'local-error',local:[]}))}
}
