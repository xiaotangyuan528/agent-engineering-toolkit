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
 const newer=await import('data:text/javascript;base64,'+Buffer.from(code.replace("client='0.8.0'","client='0.9.0'")).toString('base64'))
 assert.equal(newer.client,'0.9.0')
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
