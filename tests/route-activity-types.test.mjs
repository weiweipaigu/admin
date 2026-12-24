import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
const h=readFileSync(new URL('../index.html',import.meta.url),'utf8');
const part=(from,to)=>{const i=h.indexOf(from),j=h.indexOf(to,i);assert.ok(i>=0&&j>i);return h.slice(i,j)};
function setup(){
 const rows=[
  {id:8,title:'福州山',event_type:'family_day',additional_event_types:['adult'],route_group_key:'route-8',default_price:600,location:'福州山入口'},
  {id:27,title:'福州山（夜觀）',event_type:'night',additional_event_types:[],route_group_key:'route-8',default_price:500,location:'夜觀入口'},
  {id:9,title:'富陽',event_type:'family_day',additional_event_types:['night'],route_group_key:null,location:'富陽入口'}
 ];
 const controls=new Map(), checks=['family_day','adult','night','special'].map(value=>({value,checked:false,disabled:false,dataset:{}}));
 const $=id=>{if(!controls.has(id))controls.set(id,{value:'',options:[],replaceChildren(...args){this.options=args;},add(o){this.options.push(o);}});return controls.get(id)};
 const logs=[];const ctx={routeCache:rows,routeSaving:false,$,document:{querySelectorAll(){return checks;}},Option:class{constructor(text,value){this.text=text;this.value=value}},esc:s=>s,eventTypeText:k=>k,window:{},selectWorkspaceTab:()=>{},openEventForm:()=>{},renderEventRouteOptions:id=>logs.push(['route',id]),applyEventRouteTemplate:r=>{logs.push(['template',r.id]);$('eventType').value=r.event_type;$('price').value=r.default_price;},msg:(_el,text)=>logs.push(['msg',text])};
 runInNewContext(part('const routeTypeKeys=','function renderRoutes(){')+part('window.createEventFromRoute=id=>{','window.editEvent=id=>')+';this.helpers={routeEligibleTypes,routeGroupKey,routeGroupOptions,syncRouteSuitableTypes,fillRouteSuitableTypes,routeCreateChoice}',ctx);
 return {rows,checks,$,logs,...ctx.helpers,create:ctx.window.createEventFromRoute};
}
test('primary type remains usable for old rows; extra types deduplicate; grouping uses explicit ID key',()=>{
 const s=setup();assert.deepEqual([...s.routeEligibleTypes(s.rows[0])],['family_day','adult']);assert.deepEqual([...s.routeEligibleTypes({event_type:'night',additional_event_types:['night','bad']})],['night']);assert.equal(s.routeGroupKey(s.rows[0]),s.routeGroupKey(s.rows[1]));assert.equal(s.routeGroupKey(s.rows[2]),'route-9');assert.match(s.routeCreateChoice(s.rows[0]),/value="adult"/);
});
test('edit preserves extras and primary remains checked; switching primary does not opt in old type',()=>{
 const s=setup();s.$('route_event_type').value='family_day';s.fillRouteSuitableTypes(s.rows[0]);assert.equal(s.checks.find(x=>x.value==='family_day').disabled,true);assert.equal(s.checks.find(x=>x.value==='adult').checked,true);s.$('route_event_type').value='night';s.syncRouteSuitableTypes();assert.equal(s.checks.find(x=>x.value==='family_day').checked,false);assert.equal(s.checks.find(x=>x.value==='night').checked,true);assert.equal(s.checks.find(x=>x.value==='adult').checked,true);
 s.routeGroupOptions(s.rows[1]);assert.equal(s.$('route_group_key').value,'route-8');assert.equal(s.$('route_group_key').options.filter(x=>x.value==='route-8').length,1);
 s.routeGroupOptions(s.rows[1],true);assert.equal(s.$('route_group_key').value,'');
});
test('other type without template starts a closed unsaved event, not a copy of child fee',()=>{
 const s=setup();s.$('routeCreateKind-8').value='adult';s.create(8);
 assert.deepEqual(s.logs[0],['route',8]);assert.ok(!s.logs.some(x=>x[0]==='template'));assert.equal(s.$('eventType').value,'adult');assert.equal(s.$('price').value,0);assert.equal(s.$('description').value,'');assert.equal(s.$('status').value,'closed');
});
test('primary creation applies existing template, and matching sibling type uses sibling template',()=>{
 const s=setup();s.create(8);assert.deepEqual(s.logs.slice(0,2),[['route',8],['template',8]]);assert.equal(s.$('price').value,600);
 s.rows[0].additional_event_types.push('night');s.logs.length=0;s.$('routeCreateKind-8').value='night';s.create(8);assert.deepEqual(s.logs.slice(0,2),[['route',27],['template',27]]);assert.equal(s.$('price').value,500);assert.equal(s.$('status').value,'closed');
});
test('form saves grouping and checked extras, while keeping primary event_type and existing publication flag',()=>{
 assert.match(h,/payload\.additional_event_types=\[\.\.\.document\.querySelectorAll\('\[name=routeSuitableType\]:checked'\)\]\.map\(x=>x\.value\)\.filter\(k=>k!==payload\.event_type/);
 assert.match(h,/payload\.route_group_key=\$\('route_group_key'\)\.value\|\|null/);
 assert.match(h,/payload\.is_published=\$\('route_is_published'\)\.checked/);
});
