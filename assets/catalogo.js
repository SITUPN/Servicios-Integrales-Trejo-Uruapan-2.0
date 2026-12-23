const catalog=document.body.dataset.catalogo;
const grid=document.querySelector('#grid'),pendingGrid=document.querySelector('#pendingGrid'),pendingWrap=document.querySelector('#pendingWrap');
const q=document.querySelector('#q'),chips=document.querySelector('#chips'),count=document.querySelector('#count');
const bar=document.querySelector('#bar'),review=document.querySelector('#review'),send=document.querySelector('#send');
const dialog=document.querySelector('#summary'),summaryList=document.querySelector('#summaryList'),sendSummary=document.querySelector('#sendSummary');
let DATA=[],sub='Todo';const sel=new Map();
const esc=s=>String(s||'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const norm=s=>String(s||'').toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g,'');
function card(d){const code=d.codigo?`Código: ${d.codigo}`:(d.clave?`Clave: ${d.clave}`:'');
 return `<article class="card"><div class="photo">${d.img?`<img loading="lazy" decoding="async" width="720" height="720" src="${esc(d.img)}" alt="${esc(d.nombre)}">`:'<div class="noimg">Foto pendiente<br><small>Modelo por confirmar</small></div>'}</div><div class="body"><div class="name">${esc(d.nombre)}</div>${code?`<div class="code">${esc(code)}</div>`:''}${d.spec?`<div class="spec">${esc(d.spec)}</div>`:''}<button class="add${sel.has(d.id)?' sel':''}" data-id="${esc(d.id)}" type="button">${sel.has(d.id)?'✓ En mi lista':'＋ Agregar a mi lista'}</button></div></article>`}
function render(){const term=norm(q.value.trim());const rows=DATA.filter(d=>(sub==='Todo'||d.sub===sub)&&(!term||norm(`${d.nombre} ${d.codigo||''} ${d.clave||''} ${d.sub}`).includes(term)));
 const main=rows.filter(d=>!d.pendiente),pending=rows.filter(d=>d.pendiente);
 count.textContent=`${rows.length} productos${pending.length?` · ${pending.length} con foto pendiente`:''}`;
 grid.innerHTML=main.map(card).join('')||'<p>No se encontraron productos con foto.</p>';
 pendingWrap.hidden=!pending.length;pendingGrid.innerHTML=pending.map(card).join('');}
function waUrl(){const lines=['Hola, quiero cotización de estos productos:'];sel.forEach(d=>lines.push(`• ${d.nombre}${d.codigo?` (Código: ${d.codigo})`:d.clave?` (Clave: ${d.clave})`:''}`));lines.push('¿Me pueden cotizar producto e instalación en Uruapan?');return `https://wa.me/524522005085?text=${encodeURIComponent(lines.join('\n'))}`}
function updateBar(){const n=sel.size;bar.hidden=!n;review.textContent=`Ver mi lista (${n} producto${n===1?'':'s'})`;send.href=waUrl();sendSummary.href=waUrl();
 summaryList.innerHTML=[...sel.values()].map(d=>`<li>${esc(d.nombre)}${d.codigo?` — ${esc(d.codigo)}`:d.clave?` — ${esc(d.clave)}`:''}</li>`).join('');}
document.addEventListener('click',e=>{const b=e.target.closest('.add');if(!b)return;const d=DATA.find(x=>x.id===b.dataset.id);sel.has(d.id)?sel.delete(d.id):sel.set(d.id,d);render();updateBar();});
q.addEventListener('input',render);review.addEventListener('click',()=>dialog.showModal());
document.querySelector('#closeSummary').addEventListener('click',()=>dialog.close());
fetch(`assets/catalogos/${catalog}.json`,{cache:'force-cache'}).then(r=>{if(!r.ok)throw new Error(r.status);return r.json()}).then(async data=>{DATA=data.productos||(await Promise.all(data.partes.map(f=>fetch(`assets/catalogos/${f}`,{cache:'force-cache'}).then(r=>{if(!r.ok)throw new Error(r.status);return r.json()})))).flatMap(x=>x.productos);
 ['Todo',...new Set(DATA.map(d=>d.sub))].forEach(s=>{const b=document.createElement('button');b.type='button';b.className='chip'+(s==='Todo'?' on':'');b.textContent=s;b.onclick=()=>{sub=s;document.querySelectorAll('.chip').forEach(c=>c.classList.toggle('on',c===b));render()};chips.appendChild(b)});
 render();}).catch(()=>{count.textContent='No se pudo cargar el catálogo. Revisa tu conexión o escríbenos por WhatsApp al 452 200 5085.'});
