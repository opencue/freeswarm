import {report} from './reports.js'
import {summarizeRuns} from './insights.js'
import {actions, split} from './now.js'

const $ = id => document.getElementById(id);
const states = {
  paused: ['Szünetel','M8 5v14M16 5v14'],
  done: ['Kész', 'M4 12l5 5L20 6'],
  running: ['Folyamatban', 'M3 12h4l4-9 3 18 3-9h4'],
  review: ['Ellenőrzés', 'M20 20l-5-5M17 10a7 7 0 1 1-14 0 7 7 0 0 1 14 0'],
  blocked: ['Elakadt', 'M12 4v10m0 5v1'],
  queued: ['Várakozik', 'M12 6v6l4 2M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0'],
};
for (const [key, [label]] of Object.entries(states)) $('filter').add(new Option(label, key));
const currentTime = new Intl.DateTimeFormat('hu-HU',{ hour: '2-digit', minute: '2-digit', second: '2-digit' });
const shortDate = new Intl.DateTimeFormat('hu-HU',{ month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' });
let tasks = [], pinnedRun = new URLSearchParams(location.hash.slice(1)).get('run'), busy = false;

function node(tag, text, css) {
  const el = document.createElement(tag);
  if (text) el.textContent = text;
  if (css) el.className = css;
  return el;
}
function icon(path) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  const line = document.createElementNS(svg.namespaceURI, 'path');
  for (const [key,value] of Object.entries({ width: 15, height: 15, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', 'stroke-width': 2, 'stroke-linecap': 'round', 'stroke-linejoin': 'round', 'aria-hidden': true })) svg.setAttribute(key, value);
  line.setAttribute('d', path);
  svg.append(line);
  return svg;
}
function row(t, justDone) {
  const article = node('article', '', justDone ? 'row task arrived' : 'row task');
  const text = node('div');
  text.append(node('h3', t.title));
  if (t.note) text.append(node('p', t.note));
  actionLine(t,text);
  const agent = node('div', '', 'identity');
  const initials = t.agent.split(/[\s._-]+/).filter(Boolean).slice(0,2).map(part => part[0]).join('').toLocaleUpperCase('hu-HU');
  const avatar = node('span', initials, 'avatar');
  avatar.setAttribute('aria-hidden', 'true');
  agent.append(avatar, node('span', t.agent));
  const [label, path] = states[t.status];
  const status = node('span', '', 'status ' + t.status);
  status.append(icon(path), label);
  const when = new Date(t.updatedAt);
  const time = node('time', when.toDateString() === new Date().toDateString() ? currentTime.format(when) : shortDate.format(when));
  time.dateTime = t.updatedAt;
  time.title = when.toLocaleString('hu-HU');
  article.append(text, agent, status, time);
  if (Number.isSafeInteger(t.pr) && t.pr > 0 && t.repo && /^[\w.-]+\/[\w.-]+$/.test(t.repo)) {
    const link = node('a', '#' + t.pr);
    link.href = 'https://github.com/'+t.repo+'/pull/' + t.pr;
    link.rel = 'noopener noreferrer';
    link.target = '_blank';
    link.setAttribute('aria-label', 'GitHub PR #' + t.pr + ' megnyitása új lapon');
    link.append(icon('M5 19 19 5M6 5h13v13'));
    article.append(link);
  } else article.append(node('span', '—', 'nolink'));
  return article;
}
function showTasks(completedIds = new Set()) {
  const all = visibleTasks().filter(t => t.run === $('run').value);
  $('table').hidden=view!=='tasks'
  report(view,all,states)
  const done = all.filter(t => t.status === 'done').length;
  $('runTitle').textContent = $('run').value || 'Még nincs futás';
  $('summary').hidden = !all.length;
  $('completed').textContent = done + ' / ' + all.length + ' feladat kész';
  $('percent').textContent = Math.round(done / (all.length || 1) * 100) + '%';
  $('legend').replaceChildren();
  $('progress').replaceChildren();
  for (const [key,[label]] of Object.entries(states)) {
    const n = all.filter(t => t.status === key).length;
    if (!n) continue;
    const part = node('span', '', key);
    part.style.flex = n;
    $('progress').append(part);
    const item = node('span', label, key);
    item.append(node('b', String(n)));
    $('legend').append(item);
  }
  const term = $('search').value.trim().toLocaleLowerCase('hu-HU');
  const filter = $('filter').value;
  const found = all.filter(t => (!filter || t.status === filter) &&
    [t.title, t.note, t.agent, t.pr ? '#' + t.pr : ''].join(' ').toLocaleLowerCase('hu-HU').includes(term));
  $('count').textContent = found.length === all.length ? all.length : found.length + ' / ' + all.length;
  $('list').replaceChildren(...found.map(t => row(t, completedIds.has(t.id))));
  $('empty').hidden = found.length > 0;
  $('emptyText').textContent = all.length ? 'Nincs találat a megadott feltételekkel.' : 'Itt jelenik meg az ügynökök első bejegyzése.';
  $('reset').hidden = !all.length;
}
const sections = {
  waiting: ['review', 'Semmi nem vár rád.'],
  stuck: ['blocked', 'Semmi nem akadt el.'],
  running: ['running', 'Most nem fut semmi.'],
}
function card(t, key) {
  const article = node('article', '', 'job ' + sections[key][0])
  article.append(node('h3', t.approval && key === 'waiting' ? t.approval : t.title))
  if (t.approval && key === 'waiting') article.append(node('p', t.title))
  else if (t.note) article.append(node('p', t.note))
  const since = new Date(key === 'running' ? t.startedAt || t.updatedAt : t.updatedAt)
  const at = since.toDateString() === new Date().toDateString() ? currentTime.format(since).slice(0, 5) : shortDate.format(since)
  article.append(node('small', [key !== 'running' ? at : t.status === 'running' ? at + ' óta fut' : states[t.status][0] + ' · ' + at + ' óta', t.agent].join(' · ')))
  if (key === 'stuck' && (t.pending || t.receipt)) {
    article.append(node('small', t.pending ? 'Újraindítás folyamatban…' : t.receipt === 'done' ? 'Újraindítva.' : 'Az újraindítás nem igazolódott. Nézd meg a gépen.'))
  }
  if (t.pr > 0 && /^[\w.-]+\/[\w.-]+$/.test(t.repo || '')) {
    const link = node('a', 'Megnyitás a GitHubon (#' + t.pr + ')', 'act')
    link.href = 'https://github.com/' + t.repo + '/pull/' + t.pr
    link.rel = 'noopener noreferrer'
    link.target = '_blank'
    article.append(link)
  }
  for (const op of actions(t, controlEnabled)) {
    const button = node('button', names[op], 'act')
    button.onclick = () => confirmAction(op, t)
    article.append(button)
  }
  return article
}
function showNow() {
  const parts = split(tasks)
  for (const [key, [, quiet]] of Object.entries(sections)) {
    $(key + 'Count').textContent = parts[key].length
    $(key).replaceChildren(...(parts[key].length ? parts[key].map(t => card(t, key)) : [node('p', quiet, 'quiet')]))
  }
}
for (const button of document.querySelectorAll('.counts button')) {
  button.onclick = () => $(button.dataset.to).parentElement.scrollIntoView({behavior: 'smooth'})
}
// On a phone the three lists are the screen; everything else is one tap away.
$('more').open = !matchMedia('(max-width:760px)').matches
function clearFilters() {
  $('search').value = $('filter').value = '';
  showTasks();
}
$('search').oninput = $('filter').onchange = () => showTasks();
$('reset').onclick = clearFilters;
$('run').onchange = () => {
  pinnedRun = $('run').value;
  history.replaceState(null, '', '#' + new URLSearchParams({run:pinnedRun}));
  clearFilters();
};

function render(entries) {
  if (!Array.isArray(entries) || !entries.every(t => t && Object.hasOwn(states, t.status) &&
    typeof t.run === 'string' && typeof t.agent === 'string' && Number.isFinite(Date.parse(t.updatedAt)))) throw Error();
  const previous = new Map(tasks.map(t => [t.id, t.status]));
  const completedIds = new Set(entries.filter(t => t.status === 'done' &&
    previous.has(t.id) && previous.get(t.id) !== 'done').map(t => t.id));
  tasks = entries;
  const project=$('project').value
  const projects=[...new Set(tasks.map(t=>t.project||'Egyéb'))]
  $('project').replaceChildren(new Option('Minden projekt',''),...projects.map(p=>new Option(p,p)))
  if(projects.includes(project))$('project').value=project
  selectRuns()
  showTasks(completedIds);
  showNow()
  $('login').hidden = true;
  $('actions').hidden = $('board').hidden = false;
  $('sync').textContent = 'Frissítve ' + currentTime.format(new Date());
}

function api(body) {
  return fetch('/api/board', {
    credentials: 'same-origin', cache: 'no-store', signal: AbortSignal.timeout(14000),
    ...(body && { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
  });
}
function login() {
  revision=''
  $('dialog').close()
  $('project').replaceChildren()
  $('feedback').textContent=''
  tasks = [];
  pinnedRun = null;
  $('board').hidden = $('actions').hidden = true;
  $('divider').hidden = $('run').hidden = true;
  $('run').replaceChildren(); shownRuns='';
  clearFilters();
  $('sync').textContent = '';
  $('login').hidden = false;
  document.title = 'Rajnapló';
}
async function refresh() {
  if (busy || !$('login').hidden) return;
  busy = $('refresh').disabled = $('logout').disabled = true;
  try {
    const res = await api();
    if (res.status === 401) login();
    else if (res.ok) {
      const data=await res.json()
      const current=JSON.stringify(data)
      if(current!==revision){
        controlEnabled=data.controller
        pushKey=data.publicKey
        $('notify').hidden=!pushKey||!('PushManager' in window)
        $('add').hidden=!controlEnabled
        $('access').textContent=controlEnabled?'Vezérlés engedélyezve':'Csak olvasás'
        render(data.tasks)
        revision=current
      }else{
        $('sync').textContent='Frissítve '+currentTime.format(new Date())
        if (view!=='replay') report(view,visibleTasks().filter(t=>t.run===$('run').value),states)
      }
    }
    else throw Error();
    $('notice').hidden = true;
  } catch {
    $('error').textContent = $('board').hidden ? 'A feladatok nem tölthetők be.' : 'A frissítés nem sikerült. Az utolsó ismert állapot látható.';
    $('notice').hidden = false;
    $('retry').onclick = refresh;
  } finally {
    $('loading').hidden = true;
    busy = $('refresh').disabled = $('logout').disabled = false;
  }
}
$('refresh').onclick = refresh;
$('logout').onclick = async function logout() {
  if (busy) return;
  busy = $('logout').disabled = true;
  try {
    const res = await api({ action: 'logout' });
    if (!res.ok && res.status !== 401) throw Error();
    login();
    $('notice').hidden = true;
    if ('serviceWorker' in navigator) {
      const registration=await navigator.serviceWorker.getRegistration().catch(()=>null)
      const sub=await registration?.pushManager?.getSubscription().catch(()=>null)
      if (sub && !await sub.unsubscribe().catch(()=>false)) {
        $('error').textContent='Kiléptél, de az értesítéseket a böngésző beállításaiban kell kikapcsolnod.'
        $('notice').hidden=false
        $('retry').onclick=logout
        return
      }
      $('notify').dataset.active='0'
      $('notify').textContent='Értesítések'
    }
  } catch {
    $('error').textContent = 'Nem sikerült kilépni. Próbáld újra.';
    $('notice').hidden = false;
    $('retry').onclick = logout;
  } finally { busy = $('logout').disabled = false; }
};
const hex = bytes => Array.from(bytes, x => x.toString(16).padStart(2, '0')).join('');
const pairKey = 'rajnaplo-pair';
$('pair').onclick = async () => {
  $('pair').disabled = true;
  try {
    const verifier = hex(crypto.getRandomValues(new Uint8Array(32)));
    sessionStorage.setItem(pairKey, verifier);
    const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier));
    $('command').textContent = 'swarm-board approve ' + hex(new Uint8Array(digest));
    $('approval').hidden = false;
    $('pair').hidden = true;
    $('pairState').textContent = 'Jóváhagyásra várunk. Hagyd nyitva ezt a lapot.';
    const expires = Date.now() + 5 * 60 * 1000;
    async function poll() {
      if (Date.now() >= expires) {
        sessionStorage.removeItem(pairKey);
        $('command').textContent = '';
        $('approval').hidden = true;
        $('pair').disabled = $('pair').hidden = false;
        $('pairState').textContent = 'A párosítás ideje lejárt. Indítsd újra.';
        return;
      }
      try {
        const res = await api({ action: 'pair', verifier: sessionStorage.getItem(pairKey) });
        if (res.status === 200) {
          sessionStorage.removeItem(pairKey);
          location.reload();
          return;
        }
        $('pairState').textContent = res.status >= 500 ? 'A szolgáltatás nem elérhető. Újrapróbáljuk…' : 'Jóváhagyásra várunk. Hagyd nyitva ezt a lapot.';
      } catch { $('pairState').textContent = 'Megszakadt a kapcsolat. Újrapróbáljuk…'; }
      setTimeout(poll, 5000);
    }
    setTimeout(poll, 5000);
  } catch {
    $('pair').disabled = false;
    $('pairState').textContent = 'A párosításhoz biztonságos kapcsolat és engedélyezett munkamenet-tárolás kell.';
  }
};
$('copy').onclick = async () => {
  try {
    await navigator.clipboard.writeText($('command').textContent);
    $('copy').textContent = 'Parancs másolva';
    setTimeout(() => { $('copy').textContent = 'Parancs másolása'; }, 2000);
  } catch { $('pairState').textContent = 'Jelöld ki a parancsot, majd másold a vágólapra.'; }
};
let controlEnabled=false
let pushKey=''
let view='tasks'
document.addEventListener('keydown', event => {
  if (!(event.metaKey || event.ctrlKey) || event.altKey || event.key.toLowerCase() !== 'k') return;
  if (!$('login').hidden || $('dialog').open) return;
  event.preventDefault();
  $('more').open = true;
  $('tabs').querySelector('[data-view="tasks"]').click();
  $('search').focus();
  $('search').select();
});
let revision=''
const names={pause:'Szünet',resume:'Folytatás',message:'Üzenet',retry:'Újraindítás',approve:'Jóváhagyás',reject:'Elutasítás',add:'Új feladat'}
const visibleTasks=()=>tasks.filter(t=>!$('project').value||(t.project||'Egyéb')===$('project').value)
let shownRuns=''
function fillRuns(runs) {
  const groups=[['Aktív futások',runs.filter(r=>r.active)],['Korábbi futások',runs.filter(r=>!r.active)]]
    .map(([label,list])=>[label,list.map(r=>[r.run,`${r.run} – ${shortDate.format(r.at)} – ${r.done}/${r.total} kész`])]).filter(([,list])=>list.length)
  // Unchanged rows stay in place: replacing them would close a list that is open.
  const next=JSON.stringify(groups)
  if(next===shownRuns)return
  shownRuns=next
  $('run').replaceChildren(...groups.map(([label,list])=>{
    const group=node('optgroup'); group.label=label
    group.append(...list.map(([run,text])=>new Option(text,run)))
    return group
  }))
}
function selectRuns() {
  const runs=[...new Set(visibleTasks().map(t=>t.run))]
  if(!runs.includes(pinnedRun)) pinnedRun=runs[0]||null
  fillRuns(summarizeRuns(visibleTasks()))
  $('divider').hidden=$('run').hidden=runs.length<2
  $('run').value=pinnedRun||''
}
$('project').onchange=()=>{pinnedRun=null; selectRuns(); clearFilters()}
for(const tab of $('tabs').querySelectorAll('button')){
  tab.onclick=()=>{
    view=tab.dataset.view
    for(const button of $('tabs').querySelectorAll('button'))button.setAttribute('aria-pressed',String(button===tab))
    showTasks()
  }
}

function confirmAction(op,t={}) {
  const dialog=$('dialog')
  $('operation').textContent=names[op]
  $('context').textContent=op==='add'?'A feladat a helyi beérkező listára kerül. Magától nem indul el.':
    (t.approval||t.title)+' · '+t.agent+(op==='pause'?' · Legfeljebb 10 percre.':'')
  $('field').value=''
  $('field').hidden=!['add','message'].includes(op)
  $('field').required=!$('field').hidden
  $('field').maxLength=op==='message'?240:140
  $('field').placeholder=op==='message'?'Üzenet az ügynöknek':'Feladat neve'
  $('field').setAttribute('aria-label',$('field').placeholder)
  const run=$('run').value||'Beérkező'
  $('form').onsubmit=async e=>{
    e.preventDefault()
    const value=$('field').value.trim()
    if (!$('field').hidden&&!value) return
    dialog.close()
    try {
      const res=await api({action:'control',confirm:true,op,id:t.id,updatedAt:t.updatedAt,run,
        ...(op==='add'?{title:value}:op==='message'?{message:value}:{})})
      $('feedback').textContent=res.ok?'Kérés rögzítve.':res.status===409?'Közben változott a feladat. Ellenőrizd újra.':'A kérés nem engedélyezett.'
      await refresh()
    } catch { $('feedback').textContent='Nem igazolt a kérés. Frissíts, mielőtt újra próbálod.' }
  }
  dialog.showModal()
}
$('cancel').onclick=()=>$('dialog').close()
$('add').onclick=()=>confirmAction('add')
function actionLine(t,text){
  if(t.files?.length)text.append(node('span',t.files.join(' · '),'files'))
  const details=[t.model,t.inputTokens!=null||t.outputTokens!=null?((t.inputTokens??0)+(t.outputTokens??0)).toLocaleString('hu-HU')+' token':null]
  if(t.approval)details.push(t.approval,t.decision==='approve'?'Jóváhagyva':t.decision==='reject'?'Elutasítva':'Döntésre vár')
  if(t.pending) details.push(t.receipt==='accepted'?'Végrehajtás folyamatban':'Küldésre vár')
  else if(t.receipt)details.push(({accepted:'Nincs visszaigazolás',done:'Végrehajtva',failed:'Sikertelen'})[t.receipt])
  if(details.some(Boolean))text.append(node('div',details.filter(Boolean).join(' · '),'mono'))
  if(!controlEnabled||t.pending)return
  const actions=t.approval&&!t.decision?['approve','reject']:(t.controls||[])
  if(!actions.length)return
  const line=node('div','','choice')
  for(const op of actions){
    const button=node('button',names[op])
    button.onclick=()=>confirmAction(op,t)
    line.append(button)
  }
  text.append(line)
}

$('notify').onclick=async()=>{
  try{
    const registration=await navigator.serviceWorker.ready
    const existing=await registration.pushManager.getSubscription()
    if(existing && $('notify').dataset.active==='1'){
      if(!(await api({action:'subscribe',subscription:null})).ok)throw Error()
      await existing.unsubscribe()
      $('notify').dataset.active='0'
      $('notify').textContent='Értesítések'
      $('feedback').textContent='Értesítések kikapcsolva.'
      return
    }
    const sub=existing||await registration.pushManager.subscribe({userVisibleOnly:true,applicationServerKey:pushKey})
    if(!(await api({action:'subscribe',subscription:sub})).ok){if(!existing)await sub.unsubscribe();throw Error()}
    $('notify').dataset.active='1'
    $('notify').textContent='Értesítések ki'
    $('feedback').textContent='Értesítések bekapcsolva.'
  }catch{ $('feedback').textContent='Az értesítést nem sikerült engedélyezni ebben a böngészőben.' }
}
async function start(){
  const invite=new URLSearchParams(location.hash.slice(1)).get('invite')
  if(invite){
    history.replaceState(null,'',location.pathname)
    if(/^[a-f0-9]{64}$/.test(invite)) {
      try { await api({action:'pair',verifier:invite}) } catch {}
    }
  }
  if('serviceWorker' in navigator){
    navigator.serviceWorker.addEventListener('message',()=>{if(!document.hidden)refresh()})
    navigator.serviceWorker.register('/sw.js').then(async reg=>{
      const sub=await reg.pushManager?.getSubscription()
      if(sub && (await api({action:'subscribe',subscription:sub})).ok){
        $('notify').dataset.active='1'
        $('notify').textContent='Értesítések ki'
      }
    }).catch(()=>{})
  }
  document.addEventListener('visibilitychange',()=>{if(!document.hidden)refresh()})
  await refresh()
  const tick=async()=>{
    if(!document.hidden&&$('login').hidden) await refresh()
    setTimeout(tick,tasks.some(t=>['running','review','queued','paused'].includes(t.status))?5000:20000)
  }
  setTimeout(tick,5000)
}
start()
