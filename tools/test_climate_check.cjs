// Run with node --test tools/test_climate_check.cjs. No browser or hardware needed.
'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const page = fs.readFileSync(path.join(__dirname,'climate_check.html'),'utf8');
const math = page.match(/<script id="math">([\s\S]*?)<\/script>/)[1];
const {parseCsv,estimate,correct,numeric} = vm.runInNewContext(math+'\n({parseCsv,estimate,correct,numeric})');

function fixture(change=()=>{},end=1800) {
  const rows=['\ufeffdevice,local_time,uptime_s,model,co2_ppm,pm25_ug_m3,pm10_ug_m3,tvoc_ppb,temp_C,rh_pct'];
  for(let s=0;s<=end;s+=5) {
    const r={id:'AB12CD34',ts:s,up:s,temp:24.8,rh:32.1};
    change(r,s);
    if(r.skip)continue;
    const iso=new Date(Date.UTC(2026,11,13,9)+r.ts*1000).toISOString().replace('Z','+08:00');
    rows.push([r.id,iso,r.up,'2105','','','','',r.temp,r.rh].join(','));
  }
  return rows.join('\r\n')+'\r\n';
}
const data=parseCsv(fixture());
test('AirDesk BOM, timezone and blank gas fields',()=>{
  assert.equal(data.first.sec,1200);
  assert.equal(data.end.ts,Date.UTC(2026,11,13,1,30)/1000);
  assert.equal(data.tail.length,121);
  assert.equal(data.device,'AB12CD34');
});
test('positive offset and humidity residual, including previous compensation',()=>{
  const v=estimate(data,22.8,36,0);
  assert.equal(v.tempOffset,2);
  assert.equal(v.corrected.toFixed(1),'36.2');
  assert.equal(v.residual.toFixed(1),'0.2');
  const again=estimate(data,22.8,null,1);
  assert.equal(again.tempOffset,3);
  assert.equal(again.corrected,v.corrected);
  assert.equal(again.residual,null);
});
test('negative and zero offsets, Rust compensation example, humidity saturation',()=>{
  assert.equal(estimate(data,25.8,null,0).tempOffset,-1);
  assert.equal(estimate(data,25.8,null,0).corrected.toFixed(1),'30.2');
  assert.equal(estimate(data,24.8,null,0).corrected.toFixed(1),'32.1');
  assert.equal(correct(42.5,50,4).rh.toFixed(1),'61.8');
  assert.equal(correct(25,98,5).rh,100);
});
test('historical vapor pressures in hPa',()=>{
  assert.equal(correct(24.2,33.3,0).vapor.toFixed(2),'10.06');
  assert.equal(correct(24.8,32.1,0).vapor.toFixed(2),'10.05');
});
test('invalid reference, offset and numeric formats',()=>{
  for(const v of [null,undefined,NaN,'',Infinity,-50,130])assert.throws(()=>estimate(data,v,null,0));
  assert.throws(()=>estimate(data,24,150,0));
  assert.throws(()=>estimate(data,24,null,16));
  assert.throws(()=>estimate(data,5,null,0),/范围/);
  for(const v of ['',' ','0x11','NaN','1,2','22℃'])assert.throws(()=>numeric(v,-40,125));
});
test('wrong device, schema, timestamps and malformed values',()=>{
  assert.throws(()=>parseCsv('wrong'),/CSV/);
  assert.throws(()=>parseCsv(fixture(r=>r.id='DEMO')),/实机/);
  assert.throws(()=>parseCsv(fixture((r,s)=>{if(s===10)r.id='AB12CD35'})),/实机/);
  assert.throws(()=>parseCsv(fixture((r,s)=>{if(s===10)r.ts=4})),/时间戳/);
  assert.throws(()=>parseCsv(fixture(r=>r.rh=101)),/范围/);
  assert.throws(()=>parseCsv(fixture(r=>r.temp='NaN')),/范围/);
});
test('short warmup, reset, missing and stale readings',()=>{
  assert.throws(()=>parseCsv(fixture(undefined,1795)),/预热/);
  assert.throws(()=>parseCsv(fixture((r,s)=>{if(s>=1500)r.up-=1500})),/预热/);
  assert.throws(()=>parseCsv(fixture((r,s)=>{if(s>1450&&s<1500)r.skip=true})),/预热/);
  assert.throws(()=>parseCsv(fixture((r,s)=>{if(s>1450&&s<1500)r.rh=''})),/预热/);
  assert.throws(()=>parseCsv(fixture((r,s)=>{if(s>1750)r.temp=''})),/缺少/);
  assert.throws(()=>parseCsv(fixture((r,s)=>{if(s%15===0)r.skip=true})),/预热/);
});
test('last run only, duplicate serial polling, robust to one outlier',()=>{
  const csv=fixture((r,s)=>{
    if(s<300){r.up+=10000;r.temp=21;}
    else r.up-=300;
    if(s===1700)r.temp=70;
    if(s===1800)r.up-=5;
  },2100);
  const run=parseCsv(csv);
  assert.equal(run.tail.length,120);
  assert.equal(run.t,24.8);
});
test('reject drift and oscillation even with similar endpoint medians',()=>{
  assert.throws(()=>parseCsv(fixture((r,s)=>{if(s>1500)r.temp+=0.3})),/稳定/);
  assert.throws(()=>parseCsv(fixture((r,s)=>{if(s>1320&&s<1680)r.temp+=(s%10?1:-1)})),/稳定/);
});
