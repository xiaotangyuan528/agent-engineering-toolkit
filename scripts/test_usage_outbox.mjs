import {test} from 'node:test'
import assert from 'node:assert/strict'
import {createHash} from 'node:crypto'
import {mkdtempSync,readdirSync,readFileSync,unlinkSync,rmdirSync} from 'node:fs'
import {join} from 'node:path'
import {tmpdir} from 'node:os'
import {gunzipSync} from 'node:zlib'
import {DatabaseSync} from 'node:sqlite'
import {offline,clean,chunks} from '../plugins/usage-reporter/outbox.mjs'

const key='b'.repeat(64),now=Date.now()-10000
const day=n=>new Date(now+28800000-n*86400000).toISOString().slice(0,10)
const cap={version:3,parser:1,ok:true,epoch:'a'.repeat(32),seq:0,hash:null,gzip:true,limit:16384}
const sample=(n=0)=>({plan:'plus',p:5,t:now-n*86400000,coverage:'ok',state:'ok',officialRead:true,
 days:Array.from({length:90},(_,i)=>({d:day(n+i),n:10000-i-n})),local:Array.from({length:31},(_,i)=>({d:day(n+i),n:12000-i-n,i:11900-i-n,c:350,o:100}))})
const raw=packet=>packet.gzip?gunzipSync(Buffer.from(packet.body,'base64')).toString():packet.body
function setup(t){
 const dir=mkdtempSync(join(tmpdir(),'meter-check-'))
 t.after(()=>{
  for(const name of readdirSync(dir)){
   assert.match(name,/^outbox-v1\.sqlite(?:-wal|-shm|-journal)?$/);unlinkSync(join(dir,name))
  }
  rmdirSync(dir)
 })
 const state={...cap}
 const call=(action,extra={})=>offline(dir,key,{action,cap:state,...extra})
 const next=(extra={})=>call('next',extra).message
 const ack=m=>{
  const a={version:3,ok:true,committed:true,epoch:state.epoch,seq:m.seq,hash:m.hash}
  const r=call('ack',{ack:a})
  state.seq=a.seq;state.hash=a.hash;return r
 }
 return {dir,state,call,next,ack}
}
test('legacy import is idempotent and an offline week never trims the original 90/31 rows',t=>{
 const {call,next,ack,dir}=setup(t)
 for(let i=0;i<2;i++)call('enqueue',{sample:sample(7),legacy:true})
 for(let i=6;i>=0;i--)call('enqueue',{sample:sample(i)})
 assert.equal(call('status').stats.count,8)
 assert.equal(readFileSync(join(dir,'outbox-v1.sqlite')).includes(Buffer.from(day(7))),false)
 const all=new Set(),local=new Set()
 for(let i=0;i<8;i++){
  const msg=next(),data=JSON.parse(raw(msg))
  assert.equal(data.seq,i+1)
  for(const x of data.days)all.add(x.d)
  for(const x of data.local)local.add(x.d)
  ack(msg)
 }
 assert.equal(all.size,97);assert.equal(local.size,38);assert.ok(next()===undefined)
 call('enqueue',{sample:sample(7),legacy:true})
 assert.equal(call('status').stats.count,0)
})
test('reopen preserves encrypted flight, validates exact receipt and handles lost response',t=>{
 const {dir,call,state,next}=setup(t)
 call('enqueue',{sample:sample()})
 const a=next()
 assert.deepEqual(next(),a)
 assert.equal(createHash('sha256').update(raw(a)).digest('hex'),a.hash)
 for(const ack of [{ok:true,version:2},{ok:true,version:3,committed:true,epoch:cap.epoch,seq:a.seq,hash:'bad'}]){
  assert.throws(()=>call('ack',{ack}),e=>e.reason==='bad-receipt')
 }
 assert.throws(()=>offline(dir,'d'.repeat(64),{action:'status'}),e=>e.reason==='queue-locked')
 assert.equal(call('status').stats.count,1)
 assert.throws(()=>next({cap:{...state,epoch:'c'.repeat(32)}}),e=>e.reason==='device-conflict')
 assert.throws(()=>next({cap:{version:2}}),e=>e.reason==='wait-relay')
 state.seq=1;state.hash=a.hash
 const resume=call('next')
 assert.equal(resume.recover.hash,a.hash)
 assert.equal(call('ack',{ack:resume.recover}).stats.count,0)
})
test('delta uploads are daily replacements, with explicit successful coverage and zero corrections',t=>{
 const {call,next,ack}=setup(t)
 for(const j of [0,1,2]){
  const s=sample();s.t+=j
  if(j===2){s.days[5].n=0;s.local[4].o=0;s.local[4].n-=100}
  call('enqueue',{sample:s})
  const m=next(),p=JSON.parse(raw(m))
  assert.equal(p.days.length,[90,0,1][j]);assert.equal(p.local.length,[31,0,1][j])
  assert.equal(p.checked.length,31);assert.equal(p.returned.length,31)
  if(j===2)assert.equal(p.days[0].n,0)
  ack(m)
 }
})
test('splits before transmission by complete dates, bounds decoded size, gzip roundtrip',t=>{
 const {call,next,ack,state}=setup(t)
 const s=sample()
 s.groupSince=now-31*86400000
 const groups=[]
 for(const [h,p,e] of [['C','O','S'],['O','O','H'],['O','O','S'],['U','O','S'],['X','O','S']]){
  for(const b of ['R','L','D'])groups.push([h,p,e,b,2,200,4,10])
 }
 for(const row of s.local)row.b=groups
 const extra={consent:s.groupSince}
 call('enqueue',{sample:s,...extra})
 const days=new Set()
 let count=0,compressed=false
 while(true){
  const msg=next(extra);if(!msg)break
  const payload=JSON.parse(raw(msg));count++;compressed||=msg.gzip
  assert.ok(Buffer.byteLength(raw(msg))<=state.limit)
  for(const row of payload.local){assert.deepEqual(row.b.length,groups.length);assert.ok(!days.has(row.d));days.add(row.d)}
  ack(msg)
 }
 assert.ok(count>1);assert.ok(compressed);assert.equal(days.size,31)
})
test('category opt-out strips unsent evidence; never include arbitrary identifiers',t=>{
 const {call,next}=setup(t)
 const s=sample();s.groupSince=s.t;s.email='demo@example.invalid'
 s.local[0].b=[['C','O','S','R',1,500,5,4]]
 s.local[0].token='never'
 call('enqueue',{sample:s,consent:s.t})
 const payload=raw(next({consent:s.t}))
 assert.match(payload,/groupSince/);assert.doesNotMatch(payload,/never|example|email/)
 assert.doesNotMatch(raw(next()),/groupSince|"b"/)
 s.local[0].b=[['other-site','O','S','R',1,1,1,1]]
 assert.throws(()=>clean(s,{consent:s.t}))
})
test('handshake failure before any v3 may use only legacy fields; do not downgrade newer storage',t=>{
 const {call,next,dir}=setup(t)
 const s=sample();s.groupSince=now;s.local[0].b=[['C','O','S','R',1,100,2,5]]
 call('enqueue',{sample:s,consent:now})
 const msg=next({cap:{version:2}})
 assert.doesNotMatch(raw(msg),/groupSince|"b"|epoch/)
 assert.equal(call('ack',{hash:msg.hash,ack:{version:2,ok:true}}).stats.count,0)
 const db=new DatabaseSync(join(dir,'outbox-v1.sqlite'));db.exec('PRAGMA user_version=7');db.close()
 assert.throws(()=>call('status'),e=>e.reason==='newer-storage')
})
test('explicitly held batches survive, cutover and resync never backdate',t=>{
 const {call,next,ack,state}=setup(t)
 state.limit=8192
 const s=sample()
 const filtered=clean(s,{cutover:now-86400000})
 assert.equal(filtered.days.length,2);assert.equal(filtered.local.length,2)
 assert.ok(filtered.checked.every(d=>d>=day(1)))
 call('enqueue',{sample:s})
 const a=next()
 call('split',{hash:a.hash,seq:a.seq})
 const piece=next();assert.ok(raw(piece).length<raw(a).length)
 call('hold',{hash:piece.hash,seq:piece.seq,reason:'invalid'})
 assert.equal(call('status').stats.held,1)
 call('enqueue',{sample:{...s,t:s.t+1}})
 ack(next())
 call('enqueue',{sample:{...s,t:s.t+2}})
 const omitted=next();assert.equal(JSON.parse(raw(omitted)).days.length,0)
 call('resync',{hash:omitted.hash,seq:omitted.seq,d:day(0)})
 const repaired=next()
 assert.equal(JSON.parse(raw(repaired)).days[0].n,s.days[0].n);ack(repaired)
 assert.equal(call('status').stats.held,1)
})

test('an upgrade during an outstanding request preserves the original client version and exact bytes',async t=>{
 const {dir,call,next,ack}=setup(t)
 call('enqueue',{sample:sample()})
 const first=next()
 const code=readFileSync(new URL('../plugins/usage-reporter/outbox.mjs',import.meta.url),'utf8')
 const newer=await import('data:text/javascript;base64,'+Buffer.from(code.replace("client='0.10.0'","client='0.10.1'")).toString('base64'))
 assert.equal(newer.client,'0.10.1')
 const repeat=newer.offline(dir,key,{action:'next',cap}).message
 assert.deepEqual(repeat,first)
 ack(first)
 assert.equal(call('status').stats.count,0)
})
test('no v3 downgrade on opt-in, single-day HTTP 413 is isolated and later batches still drain',t=>{
 const {call,next,ack}=setup(t)
 const s=sample()
 s.days=s.days.slice(0,1);s.local=s.local.slice(0,1);s.officialRead=false;s.groupSince=s.t
 call('enqueue',{sample:s,consent:s.t})
 assert.throws(()=>next({consent:s.t,cap:{version:2}}),{reason:'wait-relay'})
 const first=next({consent:s.t})
 assert.ok(call('split',{hash:first.hash,seq:first.seq}).held)
 call('enqueue',{sample:{...s,t:s.t+1}})
 ack(next())
 assert.equal(call('status').stats.held,1)
})
test('91 day backlog holds expired snapshots and delivers recent data, including after a restart',t=>{
 const {call,next,ack}=setup(t)
 for(let i=91;i>=0;i--)call('enqueue',{sample:sample(i)})
 let count=0
 for(;;){
  const m=next()
  if(!m)break
  ack(m);count++
 }
 assert.equal(count,90)
 const stats=call('status').stats
 assert.equal(stats.count,2);assert.equal(stats.held,2)
})

function wide(){
 const s=sample(),scope=now-30*86400000,consent=now
 s.sourceSince=scope;s.groupSince=consent
 s.local=[{d:day(0),i:345,o:30,c:54,n:375,b:[
  ['O','O','H','R',1,100,10,40],['O','C','S','R',1,200,10,10],['X','X','H','L',2,25,5,4],['C','U','U','D',1,20,5,0]
 ]}]
 return {scope,consent,sample:s}
}
test('all-source packets require explicit scope and negotiated parser support',t=>{
 const {dir,state,call,next,ack}=setup(t),opts=wide()
 call('enqueue',opts)
 const db=new DatabaseSync(join(dir,'outbox-v1.sqlite'))
 assert.equal(db.prepare('PRAGMA user_version').get().user_version,2);db.close()
 assert.throws(()=>next(opts),e=>e.reason==='wait-relay')
 assert.equal(call('status').stats.count,1)
 state.sources=2
 const m=next(opts),body=JSON.parse(raw(m))
 assert.equal(body.parser,2);assert.equal(body.sourceSince,opts.scope)
 assert.equal(body.local[0].n,375)
 assert.equal(body.local[0].b.length,4)
 assert.equal(next(opts).hash,m.hash)
 ack(m);assert.equal(call('status').stats.count,0)
})
test('withdrawal redacts expanded totals in staging, queues and sealed but uncommitted packets',t=>{
 const {state,call,next,ack}=setup(t),opts=wide()
 state.sources=2
 call('enqueue',opts)
 const before=next(opts)
 const after=next()
 assert.notEqual(after.hash,before.hash)
 const body=JSON.parse(raw(after))
 assert.equal(body.local.length,0)
 assert.equal(body.days.length,90)
 assert.equal(body.parser,1)
 assert.doesNotMatch(raw(after),/sourceSince|groupSince|"b":/)
 ack(after)
 const late=clean(opts.sample)
 assert.equal(late.local.length,0)
 assert.equal(late.sourceSince,undefined)
})
test('strict validation rejects unsupported routes, incoherent totals and out-of-scope history',()=>{
 const opts=wide(),data=opts.sample,row=data.local[0]
 for(const item of [['O','url','S','R',1,1,0,0],['C','O','H','R',1,1,0,0],['C','U','H','R',1,1,0,0],['C','C','H','R',1,400,0,0]]){
  assert.throws(()=>clean({...data,local:[{...row,b:[item]}]},opts))
 }
 assert.throws(()=>clean({...data,local:[{...row,b:row.b.slice(1)}]},opts))
 assert.throws(()=>clean({...data,local:[{...row,d:day(31)}]},opts))
 assert.equal(clean(data,{...opts,scope:0}).local.length,0)
 assert.equal(clean(data,{...opts,consent:now-1}).local.length,0)
})
test('prior encrypted queues, expanded grant, crash recovery and account cutoff share one sequence',t=>{
 const {state,call,next,ack}=setup(t),opts=wide()
 call('enqueue',{sample:sample(1)})
 const first=next()
 call('enqueue',opts);state.sources=2
 assert.equal(next(opts).hash,first.hash)
 ack(first)
 const second=next(opts)
 assert.equal(second.seq,2);assert.equal(JSON.parse(raw(second)).parser,2)
 state.hash=second.hash;state.seq=2
 const lost=call('next')
 assert.equal(lost.recover.hash,second.hash)
 call('ack',{ack:lost.recover})
 assert.equal(call('status').stats.count,0)
 assert.throws(()=>clean(opts.sample,{...opts,cutover:now-1000}))
})

test('31 dense days split at date boundaries, replay correctly and compress only when negotiated',t=>{
 const {call,state,next,ack}=setup(t),opts=wide(),b=[]
 state.sources=2
 for(const h of 'OCXU')for(const r of 'OCXU')for(const method of 'RLD'){
  b.push([h,r,r==='U'?'U':'S',method,1,1200,50,30])
  if(h===r&&r!=='U')b.push([h,r,'H',method,1,1200,50,30])
 }
 opts.sample.local=Array.from({length:31},(_,i)=>({d:day(i),n:b.length*1250,i:b.length*1200,o:b.length*50,c:b.length*30,b}))
 call('enqueue',opts)
 const seen=new Set()
 let compressed=0,packets=0
 for(;;){
  const m=next(opts)
  if(!m)break
  packets++
  assert.ok(Buffer.byteLength(raw(m))<=cap.limit)
  assert.equal(next(opts).hash,m.hash)
  if(m.gzip)compressed++
  for(const row of JSON.parse(raw(m)).local){
   assert.equal(row.b.length,57)
   assert.ok(!seen.has(row.d));seen.add(row.d)
  }
  ack(m)
 }
 assert.equal(seen.size,31);assert.ok(packets>=3&&compressed>=1)
})

test('same-day repair never carries an official reading or falls back to an incompatible receiver',t=>{
 const {call,next,ack,state}=setup(t)
 const consent=now,scope=now-2*86400000
 const fix={plan:'plus',p:null,t:now,coverage:'partial',state:'unverified',days:[],
  groupSince:consent,sourceSince:scope,localOnly:true,
  local:[{d:day(1),n:11,i:10,o:1,c:3,b:[['C','C','H','R',1,10,1,3]]}]}
 const op={consent,scope}
 for(const bad of [{p:0},{days:[{d:day(1),n:9}]},{officialRead:true},{coveredFrom:day(1)}]){
  assert.throws(()=>clean({...fix,...bad},op),{reason:'invalid-queue'})
 }
 call('enqueue',{...op,sample:fix})
 assert.throws(()=>next({...op,cap:{version:2}}),{reason:'wait-relay'})
 state.sources=2
 assert.throws(()=>next(op),{reason:'wait-relay'})
 state.localOnly=true
 const p=next(op),obj=JSON.parse(raw(p))
 assert.equal(obj.localOnly,true)
 assert.equal(obj.checked,undefined)
 assert.equal(obj.p,null)
 assert.equal(obj.local[0].n,11)
 const revoked=next()
 const stripped=JSON.parse(raw(revoked))
 assert.equal(stripped.localOnly,true)
 assert.equal(stripped.local.length,0)
 assert.equal(stripped.sourceSince,undefined)
 assert.equal(ack(revoked).stats.count,0)
})
