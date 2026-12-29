import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {createServer} from 'node:http';
import {readFile,mkdtemp,rm} from 'node:fs/promises';
import {resolve} from 'node:path';
import {tmpdir} from 'node:os';
// All data and authentication in this test are synthetic; no network access.
function installMock(){
 const mode=new URLSearchParams(location.search).get('mode')||'admin';
 const person={id:101,registration_id:41,name:'QA 參加者',birthday:'2018-01-01'};
 const registration={id:41,event_id:7,name:'QA 聯絡人',phone:'0000000000',email:'qa@example.invalid',quantity:1,status:'pending',payment_status:'unpaid',created_at:'2026-12-01',participants:[person]};
 const waitlisted={...registration,id:42,status:'waitlisted',quantity:2,participants:[]};
 const event={id:7,title:'QA 測試活動',event_date:'2027-01-09',start_time:'10:00:00',end_time:'12:00:00',location:'QA 測試地點',capacity:10,price:600,status:'open',event_type:'family_day',route_id:null};
 const rows={routes:[],events:[event],registrations:[registration,waitlisted],participants:[person],crm_profiles:[],crm_taxonomy:[],crm_registration_notes:[{registration_id:41,note:'QA 既有私人備註'}],email_logs:[]};
 window.qaReads=[];window.qaWrites=[];
 window.supabase={createClient(){return {
  auth:{getSession:async()=>({data:{session:mode==='anonymous'?null:{user:{email:'qa@example.invalid'}}}}),signOut:async()=>({error:null})},
  rpc:async n=>{if(n==='get_event_public')return {data:[{registered:1,remaining:9}],error:null};if(n!=='site_media_is_admin')throw Error('unexpected RPC '+n);return {data:mode==='admin',error:null}},
  storage:{from(){return{getPublicUrl(){return {data:{publicUrl:''}}}}}},
  from(name){if(!Object.hasOwn(rows,name))throw Error('unexpected table '+name);
   let cols,range=false,payload;
   const q={select(c){cols=c;return this},order(){return this},eq(){return this},in(){return this},range(){range=true;return this},upsert(p){if(name!=='crm_registration_notes')throw Error('unexpected write');payload=p;return this},then(resolve){if(payload){window.qaWrites.push({name,payload});resolve({data:null,error:null})}else{window.qaReads.push({name,cols,range});resolve({data:rows[name],error:null})}}};return q
  }
 }}};
}
const mock='('+installMock.toString()+')();';
const html=(await readFile('index.html','utf8')).replace('<script src="https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2"></script>','<script>'+mock+'</script>');
assert.ok(html.includes('window.qaReads'));
const server=createServer((req,res)=>res.writeHead(200,{'content-type':'text/html; charset=utf-8'}).end(html));
await new Promise(r=>server.listen(0,'127.0.0.1',r));
const profile=await mkdtemp(resolve(tmpdir(),'route-admin-chrome-'));const chrome=spawn(process.env.CHROME_BIN||'google-chrome',['--headless=new','--no-sandbox','--disable-dev-shm-usage','--remote-debugging-port=0','--user-data-dir='+profile,'about:blank'],{stdio:['ignore','ignore','pipe']});
const sleep=ms=>new Promise(r=>setTimeout(r,ms));let ws,log='';chrome.stderr.on('data',b=>log=(log+b).slice(-2500));chrome.on('error',e=>log+=e.message);
try{
 let port;for(let i=0;i<200&&chrome.exitCode===null;i++){try{port=Number((await readFile(resolve(profile,'DevToolsActivePort'),'utf8')).split('\n')[0]);if(port)break;}catch{}await sleep(100);}
 assert.ok(port,'Chrome startup '+log);
 const pages=await (await fetch('http://127.0.0.1:'+port+'/json/list')).json();
 ws=new WebSocket(pages.find(p=>p.type==='page').webSocketDebuggerUrl);await new Promise((r,j)=>{ws.addEventListener('open',r,{once:true});ws.addEventListener('error',j,{once:true});});
 let seq=0;const pending=new Map(),errors=[];
 ws.addEventListener('message',e=>{const m=JSON.parse(e.data);if(m.id){const p=pending.get(m.id);if(p){pending.delete(m.id);m.error?p.reject(Error(JSON.stringify(m.error))):p.resolve(m.result);}}else if(m.method==='Runtime.exceptionThrown')errors.push(m.params.exceptionDetails.text+' '+(m.params.exceptionDetails.exception?.description||''));});
 const call=(method,params={})=>new Promise((resolve,reject)=>{const id=++seq;pending.set(id,{resolve,reject});ws.send(JSON.stringify({id,method,params}));});
 await call('Runtime.enable');await call('Page.enable');await call('Network.enable');await call('Network.setBlockedURLs',{urls:['https://*']});
 const ev=async expression=>{const r=await call('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true});if(r.exceptionDetails)throw Error(JSON.stringify(r.exceptionDetails));return r.result.value;};
 const wait=async expr=>{for(let i=0;i<100;i++){if(await ev(expr).catch(()=>false))return;await sleep(100);}throw Error('condition timed out '+expr+' '+errors.join(';'))};

 const base='http://127.0.0.1:'+server.address().port+'/';
 for(const [width,height,mobile] of [[1280,900,false],[390,844,true],[320,640,true]]){
  await call('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile});
  await call('Page.navigate',{url:base});
  await wait("!document.querySelector('#workspaceContent').hidden && !document.querySelector('[data-tab=routes]').disabled && document.querySelector('#eventsList').textContent.includes('QA 測試活動')");
  if(mobile)await ev("document.querySelector('#workspaceMenu').click()");
  const state=await ev(`(()=>{const a=document.querySelector('#advancedTools'),b=a.querySelector('[data-tab=crm]');return {open:a.open,visible:b.checkVisibility(),summary:a.querySelector('summary').innerText,main:[...document.querySelectorAll('.workspace-nav >.nav-group:first-child .tab-btn')].map(x=>x.dataset.tab),reads:window.qaReads.map(r=>r.name)}})()`);
  assert.deepEqual(state.main,['events','registrations','routes','email']);assert.equal(state.open,false);assert.equal(state.visible,false);assert.equal(state.summary,'進階工具');
  assert.ok(state.reads.every(n=>n==='routes'||n==='events'));
  await ev("document.querySelector('[data-tab=crm]').click()");
  assert.ok(await ev("document.querySelector('#crmTab').hidden&&window.qaReads.every(x=>!x.range)"));
  // Native focusable disclosure; opening alone must not read private data.
  await ev("document.querySelector('#advancedTools summary').focus()");
  assert.ok(await ev("document.activeElement===document.querySelector('#advancedTools summary')"));
  await ev("document.querySelector('#advancedTools summary').click()");
  await wait("document.querySelector('#advancedTools').open");
  assert.ok(await ev("document.querySelector('[data-tab=crm]').checkVisibility()&&window.qaReads.every(x=>!x.range)"));
  await ev("document.querySelector('[data-tab=crm]').click()");
  await wait("!document.querySelector('#crmTab').hidden&&document.querySelector('#crmList').textContent.includes('QA 參加者')");
  assert.ok(await ev("document.querySelector('#workspaceTitle').textContent==='參加者管理' && document.querySelector('[data-tab=crm]').getAttribute('aria-current')==='page' && window.qaReads.some(x=>x.name==='crm_profiles') && window.qaReads.some(x=>x.name==='crm_taxonomy')"));
  assert.ok(await ev("document.querySelector('#crmExport').disabled===false && window.qaWrites.length===0"));
  // Direct event registration workflow and private notes remain available.
  await ev("window.openRegistrations(7)");
  await wait("document.querySelector('[data-crm-note=\"41\"]')?.value==='QA 既有私人備註'");
  assert.ok(await ev("!document.querySelector('#registrationsTab').hidden && document.querySelector('#waitlistCount').textContent==='1' && document.querySelector('#participantCount').textContent==='1' && document.querySelector('#remainingCount').textContent==='9'"));
  await ev("document.querySelector('[data-reg-detail=\"41\"]').open=true;document.querySelector('[data-crm-note=\"41\"]').value='QA 修改備註';document.querySelector('[data-crm-note-save=\"41\"]').click()");
  await wait("window.qaWrites.length===1");
  assert.deepEqual(await ev("window.qaWrites[0]"),{name:'crm_registration_notes',payload:{registration_id:41,note:'QA 修改備註'}});
  assert.ok(await ev("document.querySelector('[data-reg-detail=\"41\"] .payment-select').value==='unpaid' && [...document.querySelectorAll('[data-reg-detail=\"41\"] .payment-select option')].some(o=>o.value==='refunded')"));
  // Reload resets disclosure; no CRM query is made by default.
  await call('Page.navigate',{url:base});await wait("!document.querySelector('#workspaceContent').hidden && !document.querySelector('[data-tab=routes]').disabled && document.querySelector('#eventsList').textContent.includes('QA 測試活動')");
  assert.ok(await ev("!document.querySelector('#advancedTools').open&&window.qaReads.every(x=>!x.range)"));
  console.log('Admin CRM disclosure, notes, waitlist, payment controls',width,'OK');
 }
 for(const mode of ['anonymous','nonadmin']){
  await call('Page.navigate',{url:base+'?mode='+mode});
  await wait("!document.querySelector('#loginSection').hidden && document.querySelector('#adminSection').hidden");
  await sleep(200);
  assert.ok(await ev("document.querySelector('#adminSection').hidden&&window.qaReads.length===0&&window.qaWrites.length===0"));
  console.log(mode,'denied without loading CRM or registrations');
 }
 assert.deepEqual(errors,[],'unexpected runtime errors');
 console.log('Admin advanced CRM checks passed; no real data or email accessed.');
}finally{ws?.close();chrome.kill();server.close();await sleep(250);await rm(profile,{recursive:true,force:true}).catch(()=>{});}
