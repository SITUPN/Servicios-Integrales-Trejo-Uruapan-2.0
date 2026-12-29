// Amplía la foto recortando solo márgenes vacíos: detecta el producto
// (incluido el rectángulo blanco interior de fotos viejas) y escala sin
// recortar el producto, que queda al ~96% del ancho de la tarjeta.
function fitProductImage(img) {
  if (!img || img.dataset.fitted) return;
  img.dataset.fitted = '1';
  const apply = () => {
    try {
      const S = 200, canvas = document.createElement('canvas');
      canvas.width = S; canvas.height = S;
      const ctx = canvas.getContext('2d', { willReadFrequently: true });
      const bbox = (sx, sy, sw, sh, th) => {
        ctx.drawImage(img, sx, sy, sw, sh, 0, 0, S, S);
        const d = ctx.getImageData(0, 0, S, S).data;
        const corner = (x, y) => { const i = (y * S + x) * 4; return [d[i], d[i + 1], d[i + 2]]; };
        const cs = [corner(2, 2), corner(S - 3, 2), corner(2, S - 3), corner(S - 3, S - 3)];
        const bg = [0, 1, 2].map(k => cs.map(c => c[k]).sort((a, b) => a - b)[1]);
        let x0 = S, y0 = S, x1 = -1, y1 = -1, n = 0;
        for (let y = 0; y < S; y++) for (let x = 0; x < S; x++) {
          const i = (y * S + x) * 4;
          if (Math.max(Math.abs(d[i] - bg[0]), Math.abs(d[i + 1] - bg[1]), Math.abs(d[i + 2] - bg[2])) > th) {
            n++; if (x < x0) x0 = x; if (x > x1) x1 = x; if (y < y0) y0 = y; if (y > y1) y1 = y;
          }
        }
        return n < 20 ? [0, 0, 1, 1] : [x0 / S, y0 / S, (x1 + 1) / S, (y1 + 1) / S];
      };
      const W = img.naturalWidth, H = img.naturalHeight;
      if (!W || !H) return;
      const b1 = bbox(0, 0, W, H, 10);
      const b2 = bbox(b1[0] * W, b1[1] * H, (b1[2] - b1[0]) * W, (b1[3] - b1[1]) * H, 14);
      let bx0 = b1[0] + b2[0] * (b1[2] - b1[0]), by0 = b1[1] + b2[1] * (b1[3] - b1[1]);
      let bx1 = b1[0] + b2[2] * (b1[2] - b1[0]), by1 = b1[1] + b2[3] * (b1[3] - b1[1]);
      const bw = bx1 - bx0, bh = by1 - by0;
      bx0 = Math.max(0, bx0 - bw * 0.05); bx1 = Math.min(1, bx1 + bw * 0.05);
      by0 = Math.max(0, by0 - bh * 0.08); by1 = Math.min(1, by1 + bh * 0.08);
      const ar = W / H, dw = Math.min(1, ar), dh = Math.min(1, 1 / ar);
      const pw = (bx1 - bx0) * dw, ph = (by1 - by0) * dh;
      const s = Math.max(1, Math.min(2.8, 0.96 / Math.max(pw, ph)));
      if (s <= 1.02) return;
      const cx = 0.5 + ((bx0 + bx1) / 2 - 0.5) * dw, cy = 0.5 + ((by0 + by1) / 2 - 0.5) * dh;
      img.style.transform = `translate(${s * (0.5 - cx) * 100}%, ${s * (0.5 - cy) * 100}%) scale(${s})`;
    } catch (e) { /* foto tal cual si no se puede analizar */ }
  };
  if (img.complete && img.naturalWidth) apply(); else img.addEventListener('load', apply, { once: true });
}
function fitProductImages(root) {
  (root || document).querySelectorAll('img[data-fit-product]').forEach(fitProductImage);
}
const catalog=document.body.dataset.catalogo;
const grid=document.querySelector('#grid'),pendingGrid=document.querySelector('#pendingGrid'),pendingWrap=document.querySelector('#pendingWrap');
const q=document.querySelector('#q'),chips=document.querySelector('#chips'),count=document.querySelector('#count');
const bar=document.querySelector('#bar'),review=document.querySelector('#review'),send=document.querySelector('#send');
const dialog=document.querySelector('#summary'),summaryList=document.querySelector('#summaryList'),sendSummary=document.querySelector('#sendSummary');
let DATA=[],sub='Todo';const sel=new Map();
const esc=s=>String(s||'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const norm=s=>String(s||'').toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g,'');
const codeOf=d=>[d.codigo,d.clave].filter(Boolean).join(' · ');
function card(d){const code=codeOf(d);
 return `<article class="card"><div class="photo">${d.img?`<img data-fit-product loading="lazy" decoding="async" width="720" height="720" src="${esc(d.img)}" alt="${esc(d.nombre)}">`:'<div class="noimg">Foto pendiente<br><small>Modelo por confirmar</small></div>'}</div><div class="body"><div class="name">${esc(d.nombre)}</div>${code?`<div class="code">Código: ${esc(code)}</div>`:''}${d.spec?`<div class="spec">${esc(d.spec)}</div>`:''}<button class="add${sel.has(d.id)?' sel':''}" data-id="${esc(d.id)}" type="button">${sel.has(d.id)?`✓ En mi lista · Cantidad: ${sel.get(d.id).qty}`:'+ Agregar a mi lista'}</button></div></article>`}
function render(){const term=norm(q.value.trim());const rows=DATA.filter(d=>(sub==='Todo'||d.sub===sub)&&(!term||norm(`${d.nombre} ${d.codigo||''} ${d.clave||''} ${d.sub}`).includes(term)));
 const main=rows.filter(d=>!d.pendiente),pending=rows.filter(d=>d.pendiente);
 count.textContent=`${rows.length} productos${pending.length?` · ${pending.length} con foto pendiente`:''}`;
 grid.innerHTML=main.map(card).join('')||'<p>No se encontraron productos con foto.</p>';
 pendingWrap.hidden=!pending.length;pendingGrid.innerHTML=pending.map(card).join('');fitProductImages(document);}
function waUrl(){const lines=['Hola, quiero cotización de estos productos:'];sel.forEach(({d,qty})=>lines.push(`• ${d.nombre}${codeOf(d)?` (Código: ${codeOf(d)})`:''} · Cantidad: ${qty}`));lines.push('¿Me pueden cotizar producto e instalación en Uruapan?');return `https://wa.me/524522005085?text=${encodeURIComponent(lines.join('\n'))}`}
function updateBar(){const n=sel.size;bar.hidden=!n;review.textContent=`Ver mi lista (${n} producto${n===1?'':'s'}) · Cotizar por WhatsApp`;send.href=waUrl();sendSummary.href=waUrl();
 summaryList.innerHTML=[...sel.values()].map(({d,qty})=>`<li>${esc(d.nombre)}${codeOf(d)?` — Código: ${esc(codeOf(d))}`:''} · Cantidad: ${qty}</li>`).join('');}
document.addEventListener('click',e=>{const b=e.target.closest('.add');if(!b)return;const d=DATA.find(x=>x.id===b.dataset.id);sel.has(d.id)?sel.get(d.id).qty++:sel.set(d.id,{d,qty:1});render();updateBar();});
q.addEventListener('input',render);review.addEventListener('click',()=>dialog.showModal());
document.querySelector('#closeSummary').addEventListener('click',()=>dialog.close());
grid.innerHTML=Array.from({length:8},()=>'<div class="skeleton" aria-hidden="true"><div class="ph"></div><div class="ln"></div><div class="ln"></div></div>').join('');
fetch(`assets/catalogos/${catalog}.json`,{cache:'no-cache'}).then(r=>{if(!r.ok)throw new Error(r.status);return r.json()}).then(async data=>{
 if(data&&Array.isArray(data.partes)){const parts=await Promise.all(data.partes.map(part=>fetch(`assets/catalogos/${part}`,{cache:'no-cache'}).then(r=>{if(!r.ok)throw new Error(r.status);return r.json()})));data={productos:parts.flatMap(p=>Array.isArray(p)?p:(p.productos||[]))};}
 DATA=data.productos||[];
 ['Todo',...new Set(DATA.map(d=>d.sub))].forEach(s=>{const b=document.createElement('button');b.type='button';b.className='chip'+(s==='Todo'?' on':'');b.textContent=s;b.onclick=()=>{sub=s;document.querySelectorAll('.chip').forEach(c=>c.classList.toggle('on',c===b));render()};chips.appendChild(b)});
 render();}).catch(()=>{count.textContent='No se pudo cargar el catálogo. Revisa tu conexión o escríbenos por WhatsApp al 452 200 5085.';grid.innerHTML='';});
