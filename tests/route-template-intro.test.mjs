import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
const h=readFileSync(new URL('../index.html',import.meta.url),'utf8');
const source=h.slice(h.indexOf('function syncTemplateIntro('),h.indexOf('function syncRouteTemplateForm('));
const ctx={};runInNewContext(source+';this.sync=syncTemplateIntro;',ctx);const sync=ctx.sync;
test('copies detailed text exactly, preserving fee, age, transport and refund terms',()=>{
 const original='※ 收費規則\n\n參加者適齡：5 歲\n交通難度：捷運\n\n簡介：舊說明\n第二行\n\n※保險須知\n※退款規則';
 const expected=original.replace('舊說明\n第二行','新詳細說明\n第二段');
 assert.equal(sync(original,'新詳細說明\n第二段'),expected);
 assert.equal(sync(expected,'新詳細說明\n第二段'),expected);
});
test('ASCII label, empty section, consecutive heading, CRLF, blank and missing template',()=>{
 assert.equal(sync('簡介: 舊介紹\n\n※條款','新內容'),'簡介: 新內容\n\n※條款');
 assert.equal(sync('簡介：\n集合資訊：原文','新'),'簡介：新\n集合資訊：原文');
 assert.equal(sync('簡介：舊\r\n\r\n※注意','新'),'簡介：新\r\n\r\n※注意');
 assert.equal(sync('※夜觀規則','新'),'※夜觀規則\n\n簡介：新');
 assert.equal(sync(null,'新'),'簡介：新');
 assert.equal(sync('簡介：保留','   '),'簡介：保留');
});
test('literal headings or notice markers inside a previously synced detailed description do not duplicate',()=>{
 const a='介紹第一段\n※介紹中的提醒',b='不同介紹\n※新提醒';
 const template='簡介：'+a+'\n\n※原有退款規則';
 assert.equal(sync(template,a),template);
 assert.equal(sync(template,b,a),'簡介：'+b+'\n\n※原有退款規則');
});
test('Admin syncs opening/saving route form and applying its existing template, not unrelated event edits',()=>{
 assert.match(h,/route_description'\)\.addEventListener\('input',syncRouteTemplateForm\)/);
 assert.match(h,/route_default_event_description'\)\.addEventListener\('change',syncRouteTemplateForm\)/);
 assert.match(h,/syncRouteTemplateForm\(\);\n const payload=\{\}/);
 assert.match(h,/\$\("description"\)\.value=syncTemplateIntro\(r\.default_event_description\|\|DEFAULT_EVENT_DESCRIPTION,r\.description\)/);
});
