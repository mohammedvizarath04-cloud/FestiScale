'use strict';
const $ = id => document.getElementById(id);
const injected = document.querySelector('meta[name="api-url"]').content;
const candidate = ['localhost','127.0.0.1'].includes(location.hostname) ? (new URLSearchParams(location.search).get('api') || injected) : injected;
let API = '';
try {
  const url = new URL(candidate);
  if (url.protocol === 'https:' && /^[a-z0-9-]+\.execute-api\.[a-z0-9-]+\.amazonaws\.com$/i.test(url.hostname) && !url.username && !url.password) API = url.origin;
} catch (_) { /* Local preview with no configured AWS endpoint. */ }
const prices = {General:499,VIP:999,VVIP:1999};
const money = v => '₹' + Number(v).toLocaleString('en-IN');
const fmt = v => v == null ? '—' : Number(v).toLocaleString('en-IN',{maximumFractionDigits:2});
const sleep = ms => new Promise(resolve => setTimeout(resolve,ms));
const state = {mode:'live', live:null, liveSeries:[], demoSeries:Array(35).fill(0), timer:null, loading:false, polling:false, adminToken:'', cursor:null, adminEpoch:0};
function notice(id, text, error=false) { $(id).textContent=text; $(id).classList.toggle('error',error); }
function connected(ok) { $('connection').textContent=ok?'● AWS CONNECTED':API?'● AWS UNREACHABLE':'● LOCAL PREVIEW'; $('connection').style.color=ok?'var(--lime)':'var(--muted)'; }
async function request(path,options={}) {
  if (!API) throw new Error('Configure the AWS API URL first (see README).');
  const controller = new AbortController();
  const timer = setTimeout(()=>controller.abort(),18000);
  try {
    const res=await fetch(API+path,{...options,signal:controller.signal});
    let data={}; try {data=await res.json();} catch (_) {}
    if (!res.ok) {const error=new Error(data.error||data.message||`HTTP ${res.status}`);error.status=res.status;throw error;}
    return data;
  } catch (e) { if(e.name==='AbortError') throw new Error('Request timed out; booking status may be unknown. Check the ledger before retrying.'); throw e; }
  finally { clearTimeout(timer); }
}
function updateTotal(){ $('total').textContent=money(prices[$('ticket').value]*(Number($('qty').value)||0)); }
$('ticket').addEventListener('change',updateTotal); $('qty').addEventListener('input',updateTotal);
$('book-form').addEventListener('submit',async e=>{
  e.preventDefault(); $('book-btn').disabled=true; notice('book-result','Submitting to the AWS queue…');
  try {
    const data=await request('/book',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({name:$('name').value,email:$('email').value,ticket_type:$('ticket').value,quantity:Number($('qty').value)})});
    notice('book-result',`✓ Booking Queued · ${data.booking_id}. Confirmation will appear in the admin ledger after processing.`);
    e.target.reset();updateTotal();
  } catch(err){notice('book-result',err.message,true);} finally{$('book-btn').disabled=false;}
});
function drawChart(series) {
  const canvas=$('chart'), rect=canvas.getBoundingClientRect(); if(!rect.width)return;
  const dpr=window.devicePixelRatio||1; canvas.width=rect.width*dpr; canvas.height=rect.height*dpr;
  const ctx=canvas.getContext('2d');ctx.scale(dpr,dpr);
  const w=rect.width,h=rect.height,pad=30, right=w-10, bottom=h-18;
  const max=Math.max(state.mode==='demo'?100:1,...series.filter(v=>v!=null))*1.15;
  ctx.font='10px Arial';ctx.textAlign='right';ctx.fillStyle='#a3a6b2';ctx.strokeStyle='#343641';ctx.lineWidth=1;
  for(let i=0;i<=4;i++){const y=12+(bottom-12)*i/4;ctx.beginPath();ctx.moveTo(pad,y);ctx.lineTo(right,y);ctx.stroke();ctx.fillText((max*(1-i/4)).toFixed(max<10?1:0),pad-5,y+3);}
  if(!series.some(v=>v!=null)){ctx.textAlign='center';ctx.fillText('Waiting for CloudWatch datapoints…',w/2,h/2);return;}
  const point=(v,i)=>[pad+(right-pad)*i/Math.max(1,series.length-1),bottom-(bottom-12)*v/max];
  const color=state.mode==='demo'?'#ff68ad':'#d8ff53';ctx.strokeStyle=color;ctx.lineWidth=2.5;ctx.lineJoin='round';ctx.beginPath();let started=false;
  series.forEach((v,i)=>{if(v==null){started=false;return;}const [x,y]=point(v,i);if(!started){ctx.moveTo(x,y);started=true;}else ctx.lineTo(x,y);});ctx.stroke();
  series.forEach((v,i)=>{if(v==null)return;const [x,y]=point(v,i);ctx.fillStyle=color;ctx.beginPath();ctx.arc(x,y,2.5,0,Math.PI*2);ctx.fill();});
}
function renderLive(){const d=state.live||{};$('rps').textContent=fmt(d.requests_per_sec);$('queue').textContent=fmt(d.queue_length);$('invocations').textContent=fmt(d.lambda_invocations);$('instances').textContent='2';$('crowd').textContent='100';drawChart(state.liveSeries.map(x=>x.value));}
function setMode(mode){
  state.mode=mode;$('live-mode').classList.toggle('active',mode==='live');$('demo-mode').classList.toggle('active',mode==='demo');
  $('chart-badge').textContent=mode==='live'?'AWS LIVE':'SIMULATED';$('chart-caption').textContent=mode==='live'?'CloudWatch sampled request rate':'Illustrative festival traffic · not measured';
  $('mode-info').textContent=mode==='live'?'AWS telemetry: CloudWatch minute-level metrics may lag; SQS depth is approximate. Scaling is simulated.':'Illustrative traffic model, queue, invocation counts and worker scaling. These are not measured AWS values.';
  $('rps-note').textContent=mode==='live'?'CloudWatch · minute average':'Simulated demand';$('queue-note').textContent=mode==='live'?'SQS · approximate visible':'Simulated backlog';$('inv-note').textContent=mode==='live'?'CloudWatch · per minute':'Simulated invocations / min';
  if(mode==='live'){clearInterval(state.timer);state.timer=null;renderLive();}else{renderDemo(100,8,0,2);}
}
function renderDemo(crowd,rps,queue,workers){$('crowd').textContent=fmt(crowd);$('rps').textContent=fmt(rps);$('queue').textContent=fmt(queue);$('invocations').textContent=fmt(rps*60);$('instances').textContent=fmt(workers);state.demoSeries.push(rps);state.demoSeries=state.demoSeries.slice(-35);drawChart(state.demoSeries);}
function spike(peak){clearInterval(state.timer);setMode('demo');state.demoSeries=Array(35).fill(8);let step=0;let workers=2;let backlog=0;
  state.timer=setInterval(()=>{step++;const intensity=step<=12?step/12:step<=17?1:Math.max(0,1-(step-17)/22);const crowd=Math.round(100+(peak-100)*intensity);const rps=Math.round(crowd*.12);const lag=Math.max(0,step-4);const delayed=lag<=12?lag/12:lag<=17?1:Math.max(0,1-(lag-17)/22);const target=Math.max(2,Math.min(20,Math.ceil(2+18*delayed)));workers=target;backlog=Math.max(0,backlog+Math.round((rps-workers*(peak*.12/20+8))*.45));renderDemo(crowd,rps,backlog,workers);if(step>=43){clearInterval(state.timer);state.timer=null;renderDemo(100,8,0,2);}},450);
}
async function poll(){
  if(state.polling||!API){if(!API){connected(false);$('metric-status').textContent='Local preview: simulation available; deploy AWS to enable real bookings.';}return;}
  state.polling=true;
  try{const d=await request('/metrics');state.live=d;const last=state.liveSeries.at(-1);if(!last||last.minute!==d.metric_minute){state.liveSeries.push({minute:d.metric_minute,value:d.requests_per_sec});state.liveSeries=state.liveSeries.slice(-35);}else{last.value=d.requests_per_sec??last.value;}
    connected(true);$('metric-status').textContent=`AWS sample: ${d.metric_minute} · SQS in flight: ${d.in_flight} · queue observed: ${d.queue_observed_at}. Blank = no published datapoint.`;if(state.mode==='live')renderLive();
  }catch(e){connected(false);$('metric-status').textContent=`AWS metrics unavailable: ${e.message}. Any displayed AWS sample may be stale.`;}finally{state.polling=false;}
}
$('live-mode').onclick=()=>{setMode('live');poll();};$('demo-mode').onclick=()=>{if(state.mode!=='demo')setMode('demo');};$('spike-btn').onclick=()=>spike(10000);$('refresh-btn').onclick=()=>{setMode('live');poll();};
window.addEventListener('resize',()=>drawChart(state.mode==='live'?state.liveSeries.map(x=>x.value):state.demoSeries));
$('load-btn').onclick=async()=>{
  if(state.loading)return;if(!API){notice('load-result','Deploy the AWS backend first; use the visual spike button for offline simulation.',true);return;}
  if(!window.confirm('Send 100 real AWS booking requests using fictional data? This uses AWS resources.'))return;
  state.loading=true;$('load-btn').disabled=true;spike(1000);let next=0,accepted=0,failed=0,throttled=0;const start=performance.now();const run=Date.now();
  async function worker(){while(next<100){const i=next++;try{await request('/book',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({name:`Demo User ${i+1}`,email:`demo-${run}-${i}@example.com`,ticket_type:['General','VIP','VVIP'][i%3],quantity:1})});accepted++;}catch(e){failed++;if(e.status===429)throttled++;}notice('load-result',`Real load test: ${accepted+failed}/100 · queued ${accepted} · failed/unknown ${failed} · throttled ${throttled}`);await sleep(350);}}
  try{await Promise.all(Array.from({length:5},worker));notice('load-result',`Completed 100 attempts in ${((performance.now()-start)/1000).toFixed(1)}s · HTTP 202: ${accepted} · failed/unknown: ${failed} (${throttled} throttled). Worker count is visual only. Check AWS live metrics and the ledger.`,failed>0);}
  finally{state.loading=false;$('load-btn').disabled=false;poll();}
};
function tableMessage(text){const tr=document.createElement('tr'),td=document.createElement('td');td.colSpan=8;td.textContent=text;tr.append(td);$('bookings').replaceChildren(tr);}
function addRows(rows,append){if(!append)$('bookings').replaceChildren();for(const b of rows){const tr=document.createElement('tr');const values=[b.booking_id,b.name,b.email,b.ticket_type,b.quantity,money(b.total_inr),b.status,b.created_at];values.forEach((v,i)=>{const td=document.createElement('td');td.textContent=String(v??'—');if(i===6&&v==='CONFIRMED')td.className='confirmed';tr.append(td);});$('bookings').append(tr);}if(!$('bookings').children.length)tableMessage('No confirmed bookings yet. Refresh after processing.');}
async function loadBookings(append=false){const epoch=state.adminEpoch;const token=state.adminToken;const cursor=append?state.cursor:null;$('admin-btn').disabled=true;$('more-btn').disabled=true;notice('admin-result','Reading DynamoDB…');try{const data=await request('/bookings'+(cursor?'?cursor='+encodeURIComponent(cursor):''),{headers:{'X-Admin-Token':token}});if(epoch!==state.adminEpoch)return;addRows(data.bookings||[],append);state.cursor=data.next_cursor;$('more-btn').hidden=!state.cursor;notice('admin-result','DynamoDB records loaded. Scan order is not globally sorted.');}catch(e){if(epoch!==state.adminEpoch)return;notice('admin-result',e.message,true);if(!append)tableMessage('Unable to load records.');}finally{if(epoch===state.adminEpoch){$('admin-btn').disabled=false;$('more-btn').disabled=false;}}}
$('admin-form').onsubmit=e=>{e.preventDefault();state.adminEpoch++;state.adminToken=$('admin-token').value.trim();state.cursor=null;$('more-btn').hidden=true;$('admin-token').value='';tableMessage('Loading…');loadBookings();};$('more-btn').onclick=()=>loadBookings(true);$('logout-btn').onclick=()=>{state.adminEpoch++;state.adminToken='';state.cursor=null;$('admin-token').value='';$('admin-btn').disabled=false;$('more-btn').hidden=true;notice('admin-result','');tableMessage('Locked. Enter an admin token to view records.');};
setMode('live');updateTotal();poll();setInterval(()=>{if(!document.hidden)poll();},30000);
