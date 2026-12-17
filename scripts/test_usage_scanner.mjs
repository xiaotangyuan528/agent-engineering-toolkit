import {scan} from '../plugins/usage-reporter/local.mjs'
import {mkdtempSync,mkdirSync,utimesSync,writeFileSync,unlinkSync,rmdirSync} from 'node:fs'
import {zstdCompressSync} from 'node:zlib'
import {sep,resolve,join} from 'node:path'
import {tmpdir} from 'node:os'
import assert from 'node:assert/strict'
const now=Date.parse('2026-12-16T04:00:00Z'),th='test-1',day='2026-12-14'
const fileStamp=(i=0)=>new Date(Date.parse(day+'T08:00Z')+i*1000).toISOString()
const tr=(n,c=0)=>({input_tokens:n-10,output_tokens:10,total_tokens:n,cached_input_tokens:c,reasoning_output_tokens:2})
const mt=(v={})=>({timestamp:fileStamp(),type:'session_meta',payload:{timestamp:fileStamp(),account_scoped:true,creator_user_id:'member',creator_account_id:'workspace',model_provider:'openai',id:th,...v}})
const ev=(i,t,n,c)=>({timestamp:fileStamp(i),type:'event_msg',payload:{type:'token_count',info:{total_token_usage:tr(t),...(n?{last_token_usage:tr(n,c)}:{})}}})
const lr=(i,key,n)=>({timestamp:fileStamp(i),type:'token_usage_record',payload:{thread_id:th,response_id:key,usage:tr(n)}})
const marker=(i,key)=>({timestamp:fileStamp(i),type:'compacted',payload:{compaction_response_id:key}})
import {test} from 'node:test'
const settings=(i,route='openai',id=th)=>({timestamp:fileStamp(i),type:'event_msg',payload:{type:'thread_settings_applied',thread_id:id,thread_settings:{model_provider_id:route}}})
const parent=(i,key,n)=>({...lr(i,key,n),payload:{...lr(i,key,n).payload,thread_id:'parent'}})
const source=(rows,name='thread.jsonl',folder='sessions')=>({rows,folder,name})
async function run(input,pin,thread=th,boundAt=0,previousPin='',groupSince=0,sourceSince=0){
 const root=mkdtempSync(join(tmpdir(),'meter-usage-')),files=[],dirs=new Set()
 try{
  for(const {rows,name,folder,mtime=now} of input){
   const dir=join(root,folder),file=join(dir,name)
   assert.ok(resolve(file).startsWith(resolve(root)+sep))
   mkdirSync(dir,{recursive:true});dirs.add(dir)
   const bytes=Buffer.from(rows.map(x=>typeof x==='string'?x:JSON.stringify(x)).join('\n')+'\n')
   writeFileSync(file,name.endsWith('.zst')?zstdCompressSync(bytes):bytes);files.push(file)
   utimesSync(file,mtime/1000,mtime/1000)
  }
  return await scan(root,thread,pin,now,boundAt,previousPin,groupSince,sourceSince)
 }finally{
  for(const file of files)unlinkSync(file)
  for(const dir of dirs)rmdirSync(dir)
  rmdirSync(root)
 }
}
const sum=r=>r.local.reduce((s,row)=>s+row.n,0)
const sample=rows=>run([source(rows)])
const base=[mt(),lr(1,'one',100),ev(1,100,100)]
const pin=(await sample(base)).identity
assert.match(pin,/^[a-f0-9]{64}$/)
test('cached input and reasoning output are subsets, duplicate snapshots count once',async()=>{
 const r=await sample([mt(),ev(1,100,100,50),ev(2,100,100,50),ev(3,180,80,35)])
 assert.equal(r.state,'ok')
 assert.deepEqual(r.local,[{d:day,n:180,i:160,o:20,c:85}])
})
test('Zstd archives, plain twins and copied sessions',async()=>{
 const compressed=source(base,'thread.jsonl.zst','archived_sessions')
 assert.equal(sum(await run([compressed])),100)
 assert.equal(sum(await run([compressed,source(base),source(base,'copy.jsonl'),source(base,'thread.jsonl.zst')])),100)
})
test('corrupt compressed history does not hide a valid live page',async()=>{
 const r=await run([source(base),source(['{'],'other.jsonl.zst')])
 assert.equal(r.state,'partial');assert.equal(sum(r),100)
})
test('only one side of a mirrored pair is counted in either order',async()=>{
 assert.equal(sum(await sample([mt(),ev(1,100,100),lr(2,'same',100),lr(3,'same',100)])),100)
 assert.equal(sum(await sample([...base,lr(2,'two',100),ev(3,200,100)])),200)
})
test('two responses survive reset and a repeated response ID does not',async()=>{
 assert.equal(sum(await sample([...base,lr(2,'two',50),ev(2,50,50),lr(3,'two',50)])),150)
})
test('only cumulative totals, including the first lifetime baseline',async()=>{
 assert.equal(sum(await sample([mt(),ev(1,100,100),ev(2,180)])),180)
 assert.equal(sum(await sample([mt(),ev(1,1000),ev(2,1080),ev(3,30),ev(4,45)])),95)
 assert.equal(sum(await sample([mt(),ev(1,1000)])),0)
})
test('standalone, mirrored and replayed compactions',async()=>{
 for(const event of [[],[ev(2,170,70)]]){
  const r=await sample([...base,lr(2,'compact',70),...event,marker(3,'compact'),lr(4,'compact',70)])
  assert.equal(sum(r),170)
 }
})
test('cross-midnight mirror uses the response date in Shanghai',async()=>{
 const r=await sample([mt(),lr(28799,'before',100),ev(28800,100,100),lr(28801,'after',70),ev(28802,170,70)])
 assert.deepEqual(r.local.map(x=>[x.d,x.n]),[[day,100],['2026-12-15',70]])
})
test('fork replay after child start cannot duplicate parent usage',async()=>{
 const r=await sample([mt({forked_from_id:'parent'}),parent(1,'replay',100),ev(1,100,100),lr(2,'child',70),ev(2,170,70)])
 assert.equal(sum(r),70)
})
test('subagent copied ordinals and before-start history are excluded',async()=>{
 const r=await sample([mt({parent_thread_id:'parent',subagent_history_start_ordinal:4}),{...ev(2,100,100),ordinal:3},{...ev(3,170,70),ordinal:4}])
 assert.equal(sum(r),70)
 const older=await sample([mt({forked_from_id:'parent'}),lr(-1,'old',90),lr(2,'own',70)])
 assert.equal(sum(older),70)
})
test('unscoped pages and changed account/workspace cannot be attributed',async()=>{
 for(const override of [{account_scoped:false},{creator_user_id:'another'},{creator_account_id:'other'},{creator_user_id:''}]){
  const r=await run([source([mt(override),ev(1,100,100)])],pin)
  assert.equal(r.state,'unverified');assert.equal(sum(r),0)
 }
 const r=await run([source(base),source([mt({id:'legacy',account_scoped:false}),ev(1,200,200)],'legacy.jsonl')])
 assert.equal(sum(r),100);assert.equal(r.state,'partial')
})
test('reject ambiguous current-thread identities and unpinned unrelated pages',async()=>{
 const pages=[source(base),source([mt({creator_user_id:'other'}),ev(1,500,500)],'changed.jsonl')]
 assert.equal((await run(pages)).state,'unverified')
 assert.equal((await run([source(base)],null,'unknown')).state,'unverified')
 assert.equal(sum(await run([source(base)],pin,'unknown')),100)
})
test('settings must name this thread, can enable only the openai segment',async()=>{
 const custom=mt({model_provider:'custom'})
 for(const s of [settings(1,'openai','parent'),settings(1,'openai',null),settings(1,'custom')]){
  const r=await run([source([custom,s,ev(2,100,100)])],pin)
  assert.equal(r.state,'unverified');assert.equal(sum(r),0)
 }
 const r=await sample([custom,ev(1,100,100),settings(2),lr(3,'official',80),ev(3,180,80),settings(4,'custom'),ev(5,270,90)])
 assert.equal(r.state,'partial');assert.equal(sum(r),80)
})
test('no counter difference across an unknown provider boundary',async()=>{
 const r=await sample([mt(),ev(1,80,80),settings(2,'custom'),ev(3,1000,920),settings(4),ev(5,1100),ev(6,1150)])
 assert.equal(sum(r),130)
})
test('non-owned ledger and its mirror cannot leak into current thread',async()=>{
 const r=await sample([mt(),parent(1,'foreign',500),ev(1,500,500),lr(2,'mine',40),ev(2,540,40)])
 assert.equal(sum(r),40)
})
test('malformed usage and placeholders cannot inflate totals',async()=>{
 const invalid=lr(2,'bad',100);invalid.payload.usage.cached_input_tokens=101
 const placeholder=ev(3,4096,100);placeholder.payload.info.last_token_usage.total_tokens=4096
 const r=await sample([...base,invalid,placeholder,'{"type":"token_usage_record"'])
 assert.equal(r.state,'partial');assert.equal(sum(r),100)
})
test('empty, unverified and unreadable have distinct states',async()=>{
 assert.equal((await sample([mt()])).state,'empty')
 assert.equal((await run([])).state,'unverified')
 assert.equal((await sample(['{'])).state,'local-error')
})
test('same day and different eligible threads can each contribute',async()=>{
 const r=await run([source(base),source([mt({id:'second'}),ev(1,100,100)],'second.jsonl')])
 assert.equal(sum(r),200)
 assert.equal(JSON.stringify(r).includes('second'),false)
})
test('a standalone compaction cannot absorb later unrelated equal usage',async()=>{
 const r=await sample([mt(),lr(1,'compaction',70),marker(2,'compaction'),ev(3,70,70)])
 assert.equal(sum(r),140)
})
test('a dateless cumulative event advances the baseline and cannot shift tokens to a later day',async()=>{
 const r=await sample([mt(),ev(1,100,100),{...ev(2,200),timestamp:'invalid'},ev(3,230)])
 assert.equal(sum(r),130);assert.equal(r.state,'partial')
})
test('slow responses deduplicate by turn and usage even with no matching cumulative counter',async()=>{
 const start={timestamp:fileStamp(0),type:'event_msg',payload:{type:'task_started',turn_id:'long-turn'}}
 const gap=Array.from({length:12},()=>({type:'other'}))
 const r=await sample([mt(),start,lr(1,'slow',150),...gap,ev(181,1000,150)])
 assert.equal(sum(r),150)
})
test('after a member change a resumed page and the retired identity cannot pin the replacement',async()=>{
 const change=Date.parse(fileStamp(10)),before=source(base)
 const fresh=source([mt({timestamp:fileStamp(11),creator_user_id:'replacement'}),ev(12,100,100)])
 const original=source([mt({timestamp:fileStamp(11)}),ev(12,100,100)])
 assert.equal((await run([before],null,th,change)).state,'unverified')
 assert.equal((await run([original],null,th,change,pin)).state,'unverified')
 const r=await run([fresh],null,th,change,pin)
 assert.equal(sum(r),100);assert.notEqual(r.identity,pin)
 assert.equal((await run([before],r.identity,th,change,pin)).state,'unverified')
 assert.equal((await run([fresh],null,th,now+1,pin)).state,'unverified')
})
test('copied counters across Shanghai midnight stay scoped to the account and date',async()=>{
 const counter=(i,n)=>({timestamp:fileStamp(i),type:'event_msg',payload:{type:'token_count',info:{
  total_token_usage:{total_tokens:n},last_token_usage:{input_tokens:7,cached_input_tokens:5,output_tokens:3,total_tokens:10}
 }}})
 const input=[[th,'A'],[th,'A'],['other','B']].map(([id,account],k)=>source([
  mt({id,creator_account_id:account}),counter(28740,8000),counter(28740,8000),counter(28800,8010)
 ],`copy-${k}.jsonl`))
 const r=await run(input)
 assert.deepEqual(r.local.map(row=>[row.d,row.n]),[[day,10],['2026-12-15',10]])
 assert.equal((await run(input,r.identity,'other')).state,'unverified')
})

test('optional source evidence begins with consent, after provider segmentation and deduplication',async()=>{
 const logs=[source([mt({model_provider:'custom'}),lr(1,'not-eligible',99),settings(2),lr(3,'old',30),lr(5,'owned',80),ev(5,110,80),ev(8,160,50),settings(9,'custom'),lr(10,'never',100)])]
 const plain=await run(logs)
 assert.equal(sum(plain),160)
 assert.equal('b' in plain.local[0],false)
 const grouped=await run(logs,pin,th,0,'',Date.parse(fileStamp(4)))
 assert.deepEqual(grouped.local[0].b,[['C','O','S','R',1,70,10,0],['C','O','S','L',1,40,10,0]])
 assert.doesNotMatch(JSON.stringify(grouped.local),/never|custom|test-1|owned|workspace/)
 const delta=await run([source([mt(),ev(1,100),ev(2,150),ev(3,200)])],pin,th,0,'',Date.parse(fileStamp(2)))
 assert.deepEqual(delta.local[0].b,[['O','O','H','D',1,50,0,0]])
 const other=await run([source([mt({creator_account_id:'other'}),lr(2,'private',55)])],pin,th,0,'',Date.parse(fileStamp()))
 assert.equal(other.local.length,0)
})

test('a verified custom-only thread may anchor the expanded scope but the old grant stays narrow',async()=>{
 const logs=[source([mt({model_provider:'custom'}),lr(1,'gateway-id',140),ev(2,140,140)])]
 assert.equal(sum(await run(logs,'',th,0,'',Date.parse(fileStamp()))),0)
 const result=await run(logs,'',th,0,'',now,Date.parse(fileStamp()))
 assert.equal(result.identity,pin)
 assert.equal(result.state,'ok')
 assert.deepEqual(result.local[0],{d:day,n:140,i:130,o:10,c:0,b:[['C','C','H','R',1,130,10,0]]})
})
test('grant backfills four categories without transferring provider names or unrelated identities',async()=>{
 const logs=[source([mt(),lr(1,'official-r',100),ev(1,100,100),settings(2,'custom'),ev(3,155,55,15),
  settings(4,'https://sensitive.example/key'),lr(5,'tenant-x',200),settings(6,null),ev(7,1000),ev(8,1040)]),
  source([mt({id:'other',creator_account_id:'unrelated',model_provider:'custom'}),ev(8,501,501)],'unrelated.jsonl')]
 const r=await run(logs,pin,th,0,'',now,Date.parse(fileStamp()))
 assert.equal(r.state,'partial') // First cumulative-only row cannot be attributed.
 assert.equal(sum(r),395)
 const groups=r.local[0].b
 assert.equal(groups.length,4)
 assert.deepEqual(Object.fromEntries(groups.map(g=>[g[1],g[5]+g[6]])),{O:100,C:55,X:200,U:40})
 assert.equal(r.local[0].c,15)
 assert.doesNotMatch(JSON.stringify(r.local),/gateway|tenant|workspace|sensitive|https|unrelated|official|custom/i)
})
test('source scope honors consent, same-day replacement instant and rejects inherited or unverified rows',async()=>{
 const logs=[source([mt({model_provider:'custom'}),ev(1,100,100),ev(3,150),ev(5,210),lr(6,'pass',40),parent(8,'inherited',400)])]
 for(const [bound,from] of [[0,2],[2,0]]){
  const r=await run(logs,pin,th,bound?Date.parse(fileStamp(bound)):0,'',now,Date.parse(fileStamp(from)))
  assert.equal(sum(r),100)
 }
 const anon=source([mt({account_scoped:false}),ev(3,99,99)])
 assert.equal(sum(await run([anon],pin,th,0,'',now,Date.parse(fileStamp()))),0)
 assert.equal(sum(await run(logs,pin,th,0,pin,now,Date.parse(fileStamp()))),0)
 assert.equal(sum(await run(logs,pin,th,0,'',0,Date.parse(fileStamp()))),0)
})
test('unknown provider with verified identity stays distinct from an unknown account',async()=>{
 const logs=[source([mt({model_provider:null}),lr(1,'r',99),ev(1,99,99)])]
 const r=await run(logs,pin,th,0,'',now,Date.parse(fileStamp()))
 assert.deepEqual(r.local[0].b,[['U','U','U','R',1,89,10,0]])
})

test('response IDs reused by unrelated providers cannot erase legitimate usage',async()=>{
 const file=source([mt(),lr(1,'shared',100),settings(2,'custom'),lr(3,'shared',80),ev(3,180,80)])
 const r=await run([file,source(file.rows,'copy.jsonl')],pin,th,0,'',now,Date.parse(fileStamp()))
 assert.equal(sum(r),180)
 assert.deepEqual(r.local[0].b.map(g=>g[1]),['O','C'])
})

test('a scheduled read matches only the authenticated account without any live thread',async()=>{
 const root=mkdtempSync(join(tmpdir(),'meter-first-'))
 const dir=join(root,'sessions'),path=join(dir,'rollout-'+th+'.jsonl.zst')
 mkdirSync(dir)
 try{
  writeFileSync(path,zstdCompressSync(Buffer.from([mt(),lr(1,'event',100)].map(r=>JSON.stringify(r)).join('\n'))))
  utimesSync(path,now/1000,now/1000)
  const pin=(await scan(root,th,'',now)).identity
  assert.ok(pin)
  assert.equal(sum(await scan(root,'',pin,now)),100)
  assert.equal((await scan(root,'','',now)).state,'unverified')
  assert.equal((await scan(root,'','another',now)).local.length,0)
  assert.equal((await scan(root,'',pin,now,0,pin)).local.length,0)
 }finally{unlinkSync(path);rmdirSync(dir);rmdirSync(root)}
})

const cut=Date.parse(fileStamp(10))
const replacement=(await sample([mt({creator_user_id:'replacement'}),lr(1,'pin',10)])).identity
const afterChange=(pages,from=cut)=>run(pages,replacement,'',cut,pin,now,from)
test('a resumed thread contributes only after replacement, including later segments and mirrors',async()=>{
 const old=source([mt(),lr(1,'before',900),ev(1,900,900),settings(9),lr(10,'first',100),ev(10,1000,100)],'z.jsonl')
 const segment=[mt({timestamp:fileStamp(11)}),settings(12),lr(13,'more',80),ev(13,1080,80),
  settings(14,'custom'),lr(15,'extra',50),ev(15,1130,50)]
 const pages=[source(segment,'a.jsonl'),source(segment,'copy.jsonl.zst','archived_sessions'),old,
  source([mt({id:'fresh',creator_user_id:'replacement'}),ev(16,40,40)],'fresh.jsonl')]
 const r=await afterChange(pages)
 assert.equal(r.identity,replacement)
 assert.equal(sum(r),270)
 const byRoute=route=>r.local[0].b.filter(g=>g[1]===route).reduce((s,g)=>s+g[5]+g[6],0)
 assert.equal(byRoute('O'),220);assert.equal(byRoute('C'),50)
 assert.equal(sum(await afterChange(pages.slice(0,3))),230)
 assert.equal(sum(await afterChange([old],Date.parse(fileStamp(11)))),0)
 assert.doesNotMatch(JSON.stringify(r.local),/replacement|before|extra|member|test-1|[a-f0-9]{64}/)
})
test('an earlier account cannot become the signed-in identity or authorize unrelated conversations',async()=>{
 const old=source([mt(),ev(11,500,500)])
 const excluded=[
  source([mt({timestamp:fileStamp(11),id:'new-old'}),ev(12,500,500)],'new-old.jsonl'),
  source([mt({id:'other',creator_user_id:'unrelated'}),ev(12,500,500)],'other.jsonl'),
  source([mt({id:'other-space',creator_account_id:'other'}),ev(12,500,500)],'workspace.jsonl'),
  source([mt({id:'unknown',account_scoped:false}),ev(12,500,500)],'anon.jsonl')]
 assert.equal(sum(await afterChange(excluded)),0)
 assert.equal(sum(await afterChange([...excluded,old])),500)
 assert.equal(sum(await run([old],replacement,'',0,pin,now,cut)),0)
 assert.equal(sum(await run([old],replacement,'',cut,'',now,cut)),0)
 assert.equal(sum(await run([old],replacement,'',cut,pin)),0)
 assert.equal(sum(await run([old],pin,'',cut,pin,now,cut)),0)
 assert.equal(sum(await run([old],'',th,cut,pin,now,cut)),0)
})
test('replacement excludes cumulative changes straddling the boundary and preserves the next day',async()=>{
 const r=await afterChange([source([mt(),ev(9,1000),ev(11,1110),ev(12,1200),lr(28800,'next-day',40)])])
 assert.deepEqual(r.local.map(v=>[v.d,v.n]),[[day,90],['2026-12-15',40]])
})
test('a continuation can use an older header without reading that file into the 31-day totals',async()=>{
 const mtime=now-45*86400000
 const anchor={...source([mt({timestamp:new Date(mtime).toISOString()}),lr(12,'not-readable',500)],'history.jsonl','archived_sessions'),mtime}
 const segment=source([mt({timestamp:fileStamp(11)}),lr(13,'recent',80)])
 assert.equal(sum(await afterChange([segment,anchor])),80)
 assert.equal(sum(await afterChange([segment])),0)
})
test('the rebind cutoff also applies on the same day with source reporting disabled',async()=>{
 const logs=[source([mt({creator_user_id:'replacement'}),lr(1,'before',990),lr(10,'after',100)])]
 assert.equal(sum(await run(logs,replacement,'',cut,pin)),100)
})
