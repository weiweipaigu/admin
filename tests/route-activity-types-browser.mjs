import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {createServer} from 'node:http';
import {readFile,mkdtemp,rm} from 'node:fs/promises';
import {resolve} from 'node:path';
import {tmpdir} from 'node:os';
const rows=[
 {id:8,title:'QA 公園',event_type:'family_day',additional_event_types:[],route_group_key:'route-8',is_published:true,region:'測試',location:'公園入口',suitable_months:[1,2,3],min_age:3,max_age:13,default_price:600,default_capacity:10,default_start_time:'10:00:00',default_end_time:'12:00:00',duration_minutes:120,description:'QA 原詳細介紹',default_event_description:'※原收費須知\n\n簡介：QA 舊簡介\n\n※原退款規則'},
 {id:27,title:'QA 公園夜觀',event_type:'night',additional_event_types:[],route_group_key:'route-8',is_published:false,region:'測試',location:'夜觀入口',suitable_months:[1,2,3],default_price:500,default_capacity:9},
 {id:9,title:'QA 溪谷',event_type:'family_day',additional_event_types:[],route_group_key:null,is_published:false,region:'測試',location:'溪谷入口',suitable_months:[1,2,3],default_price:600,default_capacity:10}
];
const mock='window.qaWrites=[];window.supabase={createClient(){const routes='+JSON.stringify(rows)+';return {auth:{getSession:async()=>({data:{session:{user:{email:"qa@example.invalid"}}}})},rpc:async n=>{if(n!=="site_media_is_admin")throw Error("unexpected RPC "+n);return{data:true,error:null}},storage:{from(){return{getPublicUrl(){return {data:{publicUrl:""}}}}}},from(name){if(!["routes","events"].includes(name))throw Error("unexpected table "+name);let payload,id;const q={select(){return this},order(){return this},update(p){if(name!=="routes")throw Error("unsafe write");payload=p;return this},eq(k,v){id=Number(v);return this},single:async()=>{const r=routes.find(x=>x.id===id);if(!r)throw Error("unknown fixture route");window.qaWrites.push({id,payload});Object.assign(r,payload);return {data:r,error:null}},then(resolve){resolve({data:name==="routes"?routes:[],error:null})}};return q}}}};';
const html=(await readFile('index.html','utf8')).replace('<script src="https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2"></script>','<script>'+mock+'</script>');
assert.ok(html.includes('window.qaWrites'));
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
 await call('Runtime.enable');await call('Page.enable');
 const ev=async expression=>{const r=await call('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true});if(r.exceptionDetails)throw Error(JSON.stringify(r.exceptionDetails));return r.result.value;};
 const wait=async expr=>{for(let i=0;i<100;i++){if(await ev(expr).catch(()=>false))return;await sleep(100);}throw Error('condition timed out '+expr+' '+errors.join(';'))};
 await call('Emulation.setDeviceMetricsOverride',{width:1280,height:900,deviceScaleFactor:1,mobile:false});
 await call('Page.navigate',{url:'http://127.0.0.1:'+server.address().port+'/'});
 await wait("!document.querySelector('#workspaceContent').hidden && !document.querySelector('[data-tab=routes]').disabled");
 await ev("document.querySelector('[data-tab=routes]').click()");
 await wait("document.querySelectorAll('#routesList article').length===3");
 await ev("document.querySelector('#routesList button[onclick=\"editRoute(8)\"]').click()");
 assert.ok(await ev("document.querySelector('[name=routeSuitableType][value=family_day]').checked&&document.querySelector('[name=routeSuitableType][value=family_day]').disabled&&document.querySelector('#route_group_key').value==='route-8'"));
 assert.equal(await ev("document.querySelector('#route_default_event_description').value"),'※原收費須知\n\n簡介：QA 原詳細介紹\n\n※原退款規則');
 await ev("document.querySelector('#route_description').value='QA 更新詳細介紹';document.querySelector('#route_description').dispatchEvent(new Event('input'))");
 assert.equal(await ev("document.querySelector('#route_default_event_description').value"),'※原收費須知\n\n簡介：QA 更新詳細介紹\n\n※原退款規則');
 await ev("document.querySelector('[name=routeSuitableType][value=adult]').click();document.querySelector('#saveRouteBtn').click()");
 await wait("window.qaWrites.length===1&&!document.querySelector('#saveRouteBtn').disabled");
 assert.deepEqual(await ev("window.qaWrites[0].payload.additional_event_types"),['adult']);
 assert.equal(await ev("window.qaWrites[0].payload.is_published"),true);
 assert.equal(await ev("window.qaWrites[0].payload.default_price"),600);
 assert.equal(await ev("window.qaWrites[0].payload.default_event_description"),'※原收費須知\n\n簡介：QA 更新詳細介紹\n\n※原退款規則');
 assert.equal(await ev("window.qaWrites[0].payload.route_group_key"),'route-8');
 await ev("document.querySelector('#cancelRouteBtn').click();document.querySelector('#routeTypeFilter').value='adult';document.querySelector('#routeTypeFilter').dispatchEvent(new Event('change'))");
 assert.equal(await ev("document.querySelectorAll('#routesList article').length"),1);
 await ev("document.querySelector('#routeCreateKind-8').value='family_day';document.querySelector('#routesList button[onclick=\"createEventFromRoute(8)\"]').click()");
 assert.equal(await ev("document.querySelector('#description').value"),'※原收費須知\n\n簡介：QA 更新詳細介紹\n\n※原退款規則');
 await ev("document.querySelector('[data-tab=routes]').click()");
 await wait("document.querySelector('#routeCreateKind-8')");
 await ev("document.querySelector('#routeCreateKind-8').value='adult';document.querySelector('#routesList button[onclick=\"createEventFromRoute(8)\"]').click()");
 assert.ok(await ev("document.querySelector('#eventType').value==='adult'&&document.querySelector('#price').value==='0'&&document.querySelector('#description').value===''&&document.querySelector('#status').value==='closed'&&window.qaWrites.length===1"));
 await ev("document.querySelector('[data-tab=routes]').click()");
 await wait("document.querySelector('#routeTypeFilter').value==='adult'");
 await ev("document.querySelector('#routeTypeFilter').value='';document.querySelector('#routeTypeFilter').dispatchEvent(new Event('change'));document.querySelector('#routesList button[onclick=\"editRoute(9)\"]').click();document.querySelector('#route_group_key').value='route-8';document.querySelector('#saveRouteBtn').click()");
 await wait("window.qaWrites.length===2&&!document.querySelector('#saveRouteBtn').disabled");
 assert.equal(await ev("window.qaWrites[1].payload.route_group_key"),'route-8');
 assert.equal(await ev("window.qaWrites[1].payload.is_published"),false);
 await call('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
 assert.ok(await ev("document.documentElement.scrollWidth<=innerWidth+1 && document.querySelector('.route-type-choices').getBoundingClientRect().width>0"));
 assert.deepEqual(errors,[],'unexpected runtime errors');
 console.log('Admin mocked browser: multi-select save, filter, correct empty adult event form, group selection, draft preserved, mobile passed.');
}finally{ws?.close();chrome.kill();server.close();await sleep(250);await rm(profile,{recursive:true,force:true}).catch(()=>{});}
