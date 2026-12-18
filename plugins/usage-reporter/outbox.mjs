// The caller derives a local encryption key from the DPAPI-protected device.
// No bearer token, email, paths or event identifiers enter this database.
import {createHash,createCipheriv,createDecipheriv,randomBytes} from 'node:crypto'
import {DatabaseSync} from 'node:sqlite'
import {gzipSync} from 'node:zlib'
import {join} from 'node:path'
import {pathToFileURL} from 'node:url'
import {existsSync,lstatSync} from 'node:fs'

export const client='0.10.3'
const capacity=16*1024*1024,limit=16384,dayMs=86400000
const sha=s=>createHash('sha256').update(s).digest('hex')
const valid=x=>Number.isSafeInteger(x)&&x>=0
const date=t=>new Date(t+28800000).toISOString().slice(0,10)
const isDay=d=>typeof d==='string'&&/^20\d\d-\d\d-\d\d$/.test(d)&&Number.isFinite(Date.parse(d))&&new Date(d).toISOString().slice(0,10)===d
const check=(ok,reason='invalid-queue')=>{if(!ok)throw Object.assign(Error('Offline data needs review'),{reason})}
const fingerprint=row=>sha(JSON.stringify(row))
const bytes=x=>Buffer.byteLength(JSON.stringify(x))
const fieldList=['ok','unverified','local-error','official-error','unavailable']
const qualities=['ok','unverified','partial','local-error','empty']
function groups(list,row,expanded=false){
 check(Array.isArray(list)&&list.length&&list.length<=(expanded?72:24))
 const used=new Set(),left=[row.i,row.o,row.c]
 const columns=list.map(g=>{
  check(Array.isArray(g)&&g.length===8)
  const [h,p,e,b,k,i,o,c]=g
  const codes=['O','C','X','U']
  check(codes.includes(h)&&codes.includes(p)&&(expanded||p==='O')&&['R','L','D'].includes(b))
  check(p==='U'?e==='U':e==='S'||e==='H'&&h===p)
  check([k,i,o,c].every(valid)&&k>0&&k<=i+o&&c<=i)
  left[0]-=i;left[1]-=o;left[2]-=c
  const key=h+p+e+b
  check(!used.has(key));used.add(key)
  return [h,p,e,b,k,i,o,c]
 })
 check(left.every(valid)&&left[2]<=left[0])
 return columns.sort((a,b)=>a.join().localeCompare(b.join()))
}
export function clean(s,{cutover=0,consent=0,scope=0,legacy=false}={}){
 check(s&&valid(s.t)&&s.t>0&&valid(cutover)&&valid(consent)&&valid(scope))
 const today=date(s.t),cut=cutover?date(cutover):''
 check(cutover<=s.t||legacy,'clock-conflict')
 const plan=s.plan==='prolite'?'pro':s.plan,p=s.p??null
 check(['plus','pro'].includes(plan)&&(p===null||valid(p)&&p<=100))
 const state=s.state??'unverified',coverage=s.coverage??(state==='ok'?'ok':'unverified')
 check(fieldList.includes(state)&&qualities.includes(coverage))
 const out={t:s.t,plan,p,state,coverage}
 if(s.localOnly!==undefined){
  check(s.localOnly===true&&!legacy&&p===null&&!s.days?.length&&!s.officialRead&&!s.coveredFrom)
  // An opt-out can acknowledge the updated client without sending usage.
  check(s.sourceSince||!s.groupSince&&!s.local?.length&&state==='unverified'&&coverage==='unverified')
  out.localOnly=true
 }
 const groupSince=!legacy&&consent&&consent<=s.t&&s.groupSince===consent?consent:0
 const sourceSince=groupSince&&scope&&s.sourceSince===scope?scope:0
 if(sourceSince)check(sourceSince>=cutover&&sourceSince<=groupSince)
 for(const source of ['days','local']){
  const data=s[source]??[]
  check(Array.isArray(data)&&data.length<=(source==='local'?31:90))
  // An old sealed staging file may be imported after consent was revoked.
  // Its totals include all routes. Never send them as plain OpenAI values.
  if(source==='local'&&s.sourceSince&&!sourceSince){
   out.local=[];out.coverage='unverified'
   if(out.state==='ok')out.state='unverified'
   continue
  }
  const seen=new Set()
  out[source]=[]
  for(const row of data){
   const {d,n,at}=row
   check(isDay(d)&&d<=today&&valid(n)&&!seen.has(d))
   seen.add(d)
   if(d<cut)continue
   const value={d,n}
   if(source==='local'){
    const {i,o,c}=row
    check([i,o,c].every(valid)&&c<=i&&i+o===n)
    Object.assign(value,{i,o,c})
    if(groupSince&&d>=date(sourceSince||groupSince)&&row.b!=null)value.b=groups(row.b,value,!!sourceSince)
    if(sourceSince){
     check(d>=date(s.t-30*dayMs)&&at==null)
     if(d>date(sourceSince)){
      check(value.b&&value.b.reduce((n,g)=>n+g[5]+g[6],0)===n)
     }
    }
   }
   if(at!=null){
    check(valid(at)&&at>0&&at<=s.t&&at>=s.t-90*dayMs)
    value.at=at
   }
   out[source].push(value)
  }
  out[source].sort((a,b)=>a.d.localeCompare(b.d))
 }
 if(groupSince)out.groupSince=groupSince
 if(sourceSince)out.sourceSince=sourceSince
 if(legacy)out.legacy=true
 if(!legacy&&!['official-error','unavailable'].includes(state)&&(s.officialRead===true||s.coveredFrom)){
  if(s.coveredFrom)check(isDay(s.coveredFrom)&&s.coveredFrom<=today)
  const first=[cut,s.coveredFrom||'',out.days.length===90?out.days[0].d:''].sort().at(-1)
  out.checked=Array.from({length:31},(_,n)=>date(s.t-n*dayMs)).filter(d=>d>=first)
  out.returned=out.days.filter(r=>out.checked.includes(r.d)&&(r.at==null||r.at===s.t)).map(r=>r.d)
 }
 return out
}
function redact(s,consent,scope){
 if(s.sourceSince&&(s.sourceSince!==scope||s.groupSince!==consent)){
  // After withdrawal only the separately obtained official values can leave.
  // The next ordinary scan rebuilds eligible legacy estimates independently.
  s.local=[];delete s.sourceSince;delete s.groupSince
  s.coverage='unverified'
  if(s.state==='ok')s.state='unverified'
 }
 if(!s.groupSince||s.groupSince!==consent){
  for(const r of s.local)delete r.b
  delete s.groupSince
 }
 return s
}
const mark=(kind,{at,...row},s)=>fingerprint([kind==='local'?(s.legacy||at!=null?'unknown':s.coverage):'',row])
function emptyPart(s){
 const p={t:s.t,plan:s.plan,p:s.p,state:s.state,coverage:s.coverage,days:[],local:[]}
 if(s.localOnly)p.localOnly=true
 if(s.groupSince)p.groupSince=s.groupSince
 if(s.sourceSince)p.sourceSince=s.sourceSince
 if(s.legacy)p.legacy=true
 return p
}
export function chunks(s,baseline={},size=limit){
 const dates=new Map(),result=[]
 const item=d=>{if(!dates.has(d))dates.set(d,{});return dates.get(d)}
 for(const key of ['days','local'])for(const row of s[key]){
  if(s.legacy||baseline[key+row.d]!==mark(key,row,s))item(row.d)[key]=row
 }
 for(const d of s.checked||[])item(d).seen=s.returned.includes(d)
 const append=(p,d,data)=>{
  for(const key of ['days','local'])if(data[key])p[key].push(data[key])
  if(data.seen!==undefined){
   p.checked??=[];p.returned??=[];p.checked.push(d)
   if(data.seen)p.returned.push(d)
  }
 }
 let p=emptyPart(s)
 for(const [d,data] of [...dates].sort(([a],[b])=>a.localeCompare(b))){
  const candidate=structuredClone(p)
  append(candidate,d,data)
  // Leave space for the immutable protocol envelope and sequence.
  if(bytes(candidate)<=size-176){p=candidate;continue}
  check(p.days.length||p.local.length||p.checked?.length,'oversize-day')
  result.push(p);p=emptyPart(s);append(p,d,data)
  check(bytes(p)<=size-176,'oversize-day')
 }
 result.push(p)
 return result
}
function packet(meta,part){
 const obj={v:3,epoch:meta.epoch,seq:meta.seq+1,client,parser:part.sourceSince?2:1,...part}
 const raw=JSON.stringify(obj)
 check(Buffer.byteLength(raw)<=limit,'oversize-day')
 return {raw,hash:sha(raw),seq:obj.seq}
}
function forLegacy(s){
 const out=emptyPart(s)
 delete out.legacy;delete out.groupSince
 out.days=s.days;out.local=s.local.map(({b,...r})=>r)
 out.officialRead=!!s.checked?.length&&s.checked.length===31
 if(s.checked?.length&&!out.officialRead)out.coveredFrom=s.checked.at(-1)
 const raw=JSON.stringify(out)
 check(Buffer.byteLength(raw)<=20000,'oversize-day')
 return {raw,hash:sha(raw),seq:0}
}
function sealed(meta,flight){
 // Pin the *bytes*, not just their ingredients. An upgrade may change the
 // plugin version, order of JSON fields or encoder while an ACK is missing.
 return flight.sealed??(flight.v3?packet(meta,flight.parts[0]):forLegacy(flight.parts[0]))
}
function wire(p,cap,legacy=false){
 const buffer=Buffer.from(p.raw)
 const z=!legacy&&cap.gzip&&buffer.length>=8192?gzipSync(buffer,{level:1}):null
 const zipped=!!z&&z.length<=buffer.length*0.8
 return {version:legacy?2:3,seq:p.seq,hash:p.hash,body:zipped?z.toString('base64'):p.raw,gzip:zipped}
}
function codec(secret){
 check(typeof secret==='string'&&/^[a-f0-9]{64}$/.test(secret),'binding-failed')
 const key=Buffer.from(secret,'hex')
 return {
  seal(label,payload){
   const iv=randomBytes(12),cipher=createCipheriv('aes-256-gcm',key,iv)
   cipher.setAAD(Buffer.from('meter1/'+label))
   const data=Buffer.concat([cipher.update(JSON.stringify(payload),'utf8'),cipher.final()])
   return Buffer.concat([iv,cipher.getAuthTag(),data])
  },
  open(label,buf){
   try{
    const decipher=createDecipheriv('aes-256-gcm',key,buf.subarray(0,12))
    decipher.setAAD(Buffer.from('meter1/'+label));decipher.setAuthTag(buf.subarray(12,28))
    return JSON.parse(Buffer.concat([decipher.update(buf.subarray(28)),decipher.final()]).toString('utf8'))
   }catch{check(false,'queue-locked')}
  }
 }
}
function operate(db,op,secret){
 const {seal,open}=codec(secret)
 const get=(sql,...a)=>db.prepare(sql).get(...a)
 const run=(sql,...a)=>db.prepare(sql).run(...a)
 const load=key=>{const r=get('SELECT val FROM settings WHERE k=?',key);return r?open(key,r.val):null}
 const put=(key,value)=>run('INSERT OR REPLACE INTO settings VALUES(?,?)',key,seal(key,value))
 const remove=key=>run('DELETE FROM settings WHERE k=?',key)
 const meta=load('state')||{seq:0,epoch:null,baseline:{}}
 const consent=op.consent||0,scope=op.scope||0
 const status=()=>{
  const r=get("SELECT count(*) count,count(CASE WHEN held IS NOT NULL THEN 1 END) held,coalesce(sum(length(body)),0) bytes,min(t) oldest FROM pending")
  const used=Math.floor(100*r.bytes/capacity)
  return {...r,used,pressure:used>=90?'high':used>=70?'warning':'ok'}
 }
 const now=Date.now()
 if(op.action==='status')return {stats:status(),protocol:meta.epoch?3:2}
 if(op.action==='enqueue'){
  const s=clean(op.sample,op)
  // 0.8 cannot redact broader totals on withdrawal. Block it at SQLite
  // open before any expanded row becomes visible, including after a crash.
  if(s.sourceSince)db.exec('PRAGMA user_version=2')
  const id=fingerprint(s)
  if(!get('SELECT 1 FROM pending WHERE id=?',id)&&(!op.legacy||!get('SELECT 1 FROM imported WHERE id=?',id))){
   const record=seal(id,s)
   check(status().bytes+record.length<=capacity,'queue-full')
   run('INSERT INTO pending(id,t,body) VALUES(?,?,?)',id,s.t,record)
   if(op.legacy)run('INSERT INTO imported VALUES(?)',id)
   if(!load('state'))put('state',meta)
  }
  return {stored:true,stats:status()}
 }
 const cap=op.cap||{},legacy=cap.version===2
 let flight=load('flight')
 if(op.action==='next'){
  if(legacy){
   check(!meta.epoch&&!flight?.v3,'wait-relay')
  }else{
   check(cap.version===3&&cap.ok===true&&cap.parser===1&&valid(cap.seq)&&/^[a-f0-9]{32}$/.test(cap.epoch)&&cap.limit>=2048,'wait-relay')
   check(!meta.epoch||meta.epoch===cap.epoch,'device-conflict')
   if(!meta.epoch){
    meta.epoch=cap.epoch;meta.seq=cap.seq;meta.baseline={}
    if(flight&&!flight.v3){remove('flight');flight=null}
    put('state',meta)
   }
   if(cap.seq!==meta.seq){
    // A lost ACK can be recovered only when this exact sealed packet is
    // the last one committed on the server. The caller still validates it.
    check(flight?.v3&&cap.seq===meta.seq+1&&sealed(meta,flight).hash===cap.hash,'sequence-conflict')
    return {message:{version:3,seq:cap.seq,hash:cap.hash},recover:{ok:true,version:3,epoch:meta.epoch,seq:cap.seq,hash:cap.hash,committed:true}}
   }
  }
  // A committed but unacknowledged batch was handled by recovery above.
  if(flight&&flight.parts[0].t<now-90*dayMs){
   run("UPDATE pending SET held='expired' WHERE id=?",flight.id)
   remove('flight');flight=null
  }
  if(!flight){
   run("UPDATE pending SET held='expired' WHERE held IS NULL AND t<?",now-90*dayMs)
   const row=get('SELECT * FROM pending WHERE held IS NULL ORDER BY rowid LIMIT 1')
   if(!row)return {empty:true,stats:status()}
   const s=redact(open(row.id,row.body),consent,scope)
   check(!legacy||!s.groupSince&&!s.localOnly,'wait-relay')
   check(s.t<=now+300000,'clock-conflict')
   const max=legacy?20000:Math.min(limit,cap.limit)
   flight={id:row.id,v3:!legacy,max,parts:legacy?[s]:chunks(s,meta.baseline,max)}
  }else if(flight.v3&&flight.parts.some(x=>x.groupSince&&x.groupSince!==consent||x.sourceSince&&x.sourceSince!==scope)){
   for(const p of flight.parts)redact(p,consent,scope)
   delete flight.sealed
  }
  const head=flight.parts[0]
  check(!head.sourceSince||cap.sources===2,'wait-relay')
  check(!head.localOnly||cap.localOnly===true,'wait-relay')
  check(head.t>=now-90*dayMs,'expired')
  if(!flight.sealed){flight.sealed=sealed(meta,flight);put('flight',flight)}
  return {message:wire(flight.sealed,cap,legacy),stats:status()}
 }
 check(flight?.id&&flight.parts?.length,'no-flight')
 const current=flight.parts[0]
 const ready=sealed(meta,flight)
 if(op.action==='ack'){
  const ack=op.ack
  check(ack?.ok===true&&ack.version===(flight.v3?3:2),'bad-receipt')
  if(flight.v3){
   check(ack.committed===true&&ack.epoch===meta.epoch&&ack.seq===ready.seq&&ack.hash===ready.hash,'bad-receipt')
   meta.seq=ready.seq
   for(const kind of ['days','local'])for(const row of current[kind])meta.baseline[kind+row.d]=mark(kind,row,current)
   for(const key of Object.keys(meta.baseline))if(key.slice(-10)<date(now-121*dayMs))delete meta.baseline[key]
   put('state',meta)
  }else check(op.hash===ready.hash,'bad-receipt')
  flight.parts.shift()
  delete flight.sealed
  if(flight.parts.length)put('flight',flight)
  else{
   check(run('DELETE FROM pending WHERE id=?',flight.id).changes===1)
   remove('flight')
  }
  return {acknowledged:true,stats:status(),seq:meta.seq}
 }
 // These operations are allowed only after a definite non-commit response.
 check(flight.v3&&ready.hash===op.hash&&op.seq===meta.seq+1,'sequence-conflict')
 delete flight.sealed
 if(op.action==='split'){
  // A proxy can impose a smaller limit than advertised. Bisect the actual
  // set of dates, even when the rejected payload was far below that limit.
  const dates=[...new Set([...current.days,...current.local].map(r=>r.d).concat(current.checked||[]))].sort()
  if(dates.length<2){
   run("UPDATE pending SET held='oversize' WHERE id=?",flight.id)
   remove('flight')
   return {held:true,stats:status()}
  }
  const first=new Set(dates.slice(0,Math.ceil(dates.length/2)))
  const parts=[true,false].map(half=>{
   const p=emptyPart(current)
   for(const field of ['days','local','checked','returned'])if(current[field])p[field]=current[field].filter(r=>first.has(r.d??r)===half)
   return p
  })
  flight.parts.splice(0,1,...parts);put('flight',flight)
  return {split:true}
 }
 if(op.action==='resync'){
  const row=get('SELECT body FROM pending WHERE id=?',flight.id)
  const missing=open(flight.id,row.body).days.find(r=>r.d===op.d)
  check(missing&&current.returned?.includes(op.d)&&!current.days.some(r=>r.d===op.d),'sequence-conflict')
  current.days.push(missing)
  if(bytes(current)>flight.max-176)flight.parts.splice(0,1,...chunks(current,{},flight.max))
  put('flight',flight)
  return {resynced:true}
 }
 if(op.action==='hold'){
  check(['invalid','expired','oversize'].includes(op.reason))
  run('UPDATE pending SET held=? WHERE id=?',op.reason,flight.id);remove('flight')
  return {held:true,stats:status()}
 }
 check(false,'unknown-operation')
}

export function offline(dir,secret,op){
 const file=join(dir,'outbox-v1.sqlite')
 for(const p of [dir,file,file+'-wal',file+'-shm',file+'-journal'])if(existsSync(p))check(!lstatSync(p).isSymbolicLink(),'unsafe-path')
 const db=new DatabaseSync(file)
 try{
  db.exec('PRAGMA busy_timeout=1000; PRAGMA trusted_schema=OFF;')
  const version=db.prepare('PRAGMA user_version').get().user_version
  check(version<=2,'newer-storage')
  db.exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; BEGIN IMMEDIATE')
  try{
   if(version===0)db.exec('CREATE TABLE settings(k TEXT PRIMARY KEY,val BLOB NOT NULL); CREATE TABLE pending(id TEXT PRIMARY KEY,t INTEGER NOT NULL,body BLOB NOT NULL,held TEXT); CREATE TABLE imported(id TEXT PRIMARY KEY); PRAGMA user_version=1')
   const result=operate(db,op,secret)
   db.exec('COMMIT')
   return result
  }catch(e){if(db.isTransaction)db.exec('ROLLBACK');throw e}
 }finally{db.close()}
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
 try{
  let raw=''
  for await(const chunk of process.stdin){raw+=chunk;check(raw.length<=2000000)}
  const {secret,...op}=JSON.parse(raw)
  const result=offline(join(process.env.LOCALAPPDATA,'TeamCodexReporterToolkit'),secret,op)
  console.log(JSON.stringify({ok:true,...result}))
 }catch(e){
  console.log(JSON.stringify({ok:false,error:e.reason||'queue-error'}))
 }
}
