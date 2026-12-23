'use strict';
/* YouDlp : interface. Aucun framework, tout parle à l'API locale décrite dans lib/app.ahk. */
const $ = (s, r = document) => r.querySelector(s);
const $$ = (s, r = document) => [...r.querySelectorAll(s)];
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const icon = n => `<svg><use href="#i-${n}"/></svg>`;
const plural = (n, one, many = one + 's') => `${n} ${n > 1 ? many : one}`;
const norm = s => String(s || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();

const VIDEO_Q = [['best', 'Meilleure'], ['2160', '4K (2160p)'], ['1440', '1440p'], ['1080', '1080p'], ['720', '720p'], ['480', '480p'], ['360', '360p']];
const AUDIO_Q = [['320k', '320 kb/s'], ['256k', '256 kb/s'], ['192k', '192 kb/s'], ['128k', '128 kb/s']];
const THEMES = [['system', 'Comme Windows'], ['light', 'Clair'], ['dark', 'Sombre'], ['mist', 'Brume'], ['oled', 'Noir']];
const ACCENTS = [['coral', 'Corail'], ['blue', 'Bleu'], ['emerald', 'Émeraude'], ['violet', 'Violet'], ['orange', 'Orange'], ['pink', 'Rose']];
const VIEWS = ['bibliotheque', 'telechargements', 'historique', 'reglages'];

let state = null, files = [], hist = [], cfg = {}, view = 'bibliotheque', online = true;
let prefs = Object.assign({ filter: 'all', sort: 'recent', layout: 'grid', volume: 100, speed: { audio: 1, video: 1 } }, load('youdlp_prefs'));
let query = '', selecting = false, histLimit = 100;
const selected = new Set();

function load(k) { try { return JSON.parse(localStorage.getItem(k)) || {}; } catch { return {}; } }
function savePrefs() { try { localStorage.setItem('youdlp_prefs', JSON.stringify(prefs)); } catch { } }

async function get(url) { const r = await fetch(url); if (!r.ok) throw new Error(r.status); return r.json(); }
async function post(url, body) { const r = await fetch(url, { method: 'POST', body: JSON.stringify(body) }); if (!r.ok) throw new Error(r.status); return r.json(); }
async function act(action, target) { try { const r = await post('/api/action', { action, target }); await poll(); return r; } catch { toast("L'application ne répond pas."); return {}; } }

function toast(msg) {
  const t = document.createElement('div'); t.className = 'toast'; t.textContent = msg;
  $('#toasts').append(t); setTimeout(() => t.remove(), 3800);
}
function dur(s) {
  s = Math.round(s || 0); if (!s) return '';
  const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), x = String(s % 60).padStart(2, '0');
  return h ? `${h}:${String(m).padStart(2, '0')}:${x}` : `${m}:${x}`;
}
function longDur(s) { const h = Math.floor(s / 3600), m = Math.round(s % 3600 / 60); return h ? `${h} h ${String(m).padStart(2, '0')}` : `${m} min`; }
function size(b) { return b >= 1e9 ? (b / 1073741824).toFixed(1).replace('.', ',') + ' Go' : Math.max(1, Math.round(b / 1048576)) + ' Mo'; }
function date(d) {
  if (!d || d.length < 8) return '';
  const t = new Date(+d.slice(0, 4), d.slice(4, 6) - 1, +d.slice(6, 8)), days = Math.round((new Date().setHours(0, 0, 0, 0) - t) / 864e5);
  return days === 0 ? "aujourd'hui" : days === 1 ? 'hier' : t.toLocaleDateString('fr-FR', { day: 'numeric', month: 'short', year: t.getFullYear() === new Date().getFullYear() ? undefined : 'numeric' });
}
const qLabel = (t, q) => ((t === 'mp3' ? AUDIO_Q : VIDEO_Q).find(x => x[0] === String(q)) || [0, q])[1];
const kind = t => t === 'mp3' ? 'MP3' : 'MP4';

/* Avancement : au-delà de 95 % c'est vu, en dessous de 5 s rien n'a commencé */
const ratio = f => f.dur && f.pos > 5 ? Math.min(1, f.pos / f.dur) : 0;
const started = f => ratio(f) > 0 && ratio(f) < .95;

function thumb(o, extra = '', tag = 'span', attrs = '') {
  const img = o.id ? `<img src="https://i.ytimg.com/vi/${esc(o.id)}/mqdefault.jpg" alt="" loading="lazy">` : icon(o.type === 'mp3' ? 'note' : 'play');
  return `<${tag} class="thumb" ${attrs}>${img}${extra}</${tag}>`;
}
/* Miniature absente ou hors ligne : on retombe sur l'icône */
document.addEventListener('error', e => { if (e.target.matches?.('.thumb img')) e.target.outerHTML = icon('play'); else if (e.target.id === 'ab-cover') e.target.removeAttribute('src'); }, true);
document.addEventListener('load', e => { if (e.target.matches?.('.thumb img') && e.target.naturalWidth === 120) e.target.outerHTML = icon('play'); }, true);

/* ---------------------------------------------------------------- Synchronisation avec l'app */
let polling = null, lastRev = -1, running = null;
/* Une seule synchronisation à la fois : un appel pendant une autre attend celle-ci puis relance */
function poll() { return running = (running || Promise.resolve()).then(sync); }
async function sync() {
  clearTimeout(polling);
  try {
    const s = await get('/api/state');
    if (s.rev !== lastRev) {
      const lib = await get('/api/library'); files = lib.files; hist = lib.history;
      state = s; lastRev = s.rev; online = true;
      refreshView();
    } else { state = s; online = true; updateJob(); }
    renderChrome();
    if (s.pending) await openPending();
  } catch { online = false; renderNotices(); }
  clearTimeout(polling);
  polling = setTimeout(poll, document.hidden ? 4000 : online ? (state?.job ? 700 : 1300) : 2500);
}
document.addEventListener('visibilitychange', () => { if (!document.hidden) poll(); });

function renderChrome() {
  const n = state.queue.length + (state.job ? 1 : 0), dl = $('#nav-dl'), st = $('#nav-set');
  dl.hidden = !n && !state.errors.length; dl.textContent = n || '!';
  st.hidden = !state.engine.appReady; st.textContent = '1';
  const m = $('#mini-job'), j = state.job;
  m.hidden = !j || view === 'telechargements';
  if (j) m.innerHTML = `<strong>${esc(j.title || j.url)}</strong><span class="track"><i id="mini-bar"></i></span><span class="num" id="mini-num"></span>`;
  if (!j) document.title = 'YouDlp';
  updateJob();
  renderNotices();
}

let noticeHtml = '';
function renderNotices() {
  const out = [], e = state?.engine;
  if (!online) out.push(`<div class="notice bad"><p><strong>YouDlp est fermé.</strong> Relance l'application pour continuer, cette page se reconnectera toute seule.</p></div>`);
  else if (state) {
    if (state.auth) out.push(`<div class="notice"><p><strong>YouTube demande une vérification.</strong> ${state.authRunning ? "Connecte-toi dans la fenêtre ouverte, puis ferme-la." : 'Connecte-toi une fois, la file reprendra toute seule.'}</p>${state.authRunning ? '' : '<button class="btn primary" data-act="login">Me connecter</button><button class="btn" data-act="auth-retry">Réessayer</button>'}</div>`);
    if (!e.ready) out.push(`<div class="notice"><p><strong>Préparation du premier lancement.</strong> ${esc(e.running ? e.text + '…' : e.text || 'Installation des outils de téléchargement…')} Tu peux déjà ajouter des liens.</p>${e.running ? '' : '<button class="btn" data-act="update">Réessayer</button>'}</div>`);
    if (state.hold) out.push(`<div class="notice"><p><strong>${esc(state.hold)}</strong></p><button class="btn" data-act="auth-retry">Réessayer</button></div>`);
    if (state.warning) out.push(`<div class="notice"><p>${esc(state.warning)}</p><button class="btn" data-act="go" data-to="reglages">Changer de dossier</button></div>`);
  }
  const html = out.join('');
  if (html !== noticeHtml) $('#notices').innerHTML = noticeHtml = html;
}

/* ------------------------------------------------------------------------------ Navigation */
function route() {
  const h = location.hash.slice(1);
  view = VIEWS.includes(h) ? h : 'bibliotheque';
  $$('[data-nav]').forEach(a => a.toggleAttribute('aria-current', a.dataset.nav === view));
  selecting = false; selected.clear(); query = '';
  render(); if (state) renderChrome();
  scrollTo(0, 0);
}
addEventListener('hashchange', route);

function render() { if (state) ({ bibliotheque: renderLibrary, telechargements: renderDownloads, historique: renderHistory, reglages: renderSettings })[view](); }
/* Rafraîchissement automatique : ne vole ni le focus ni un champ en cours d'édition */
function refreshView() {
  if (!$('#view').firstChild) return;
  if (view === 'reglages') return updateEngineRow();
  const a = document.activeElement, id = a?.id, sel = id && 'selectionStart' in a ? a.selectionStart : null;
  if (view === 'bibliotheque') renderItems(); else if (view === 'historique') renderHistItems(); else render();
  if (id && document.activeElement !== a) { const n = document.getElementById(id); n?.focus(); if (sel != null) n?.setSelectionRange?.(sel, sel); }
}

/* ---------------------------------------------------------------------------- Bibliothèque */
const FILTERS = [['all', 'Tout'], ['mp4', 'Vidéos'], ['mp3', 'Musiques'], ['fav', 'Favoris']];
const SORTS = { recent: ['Plus récents', (a, b) => b.date.localeCompare(a.date)], old: ['Plus anciens', (a, b) => a.date.localeCompare(b.date)], alpha: ['Titre A à Z', (a, b) => a.title.localeCompare(b.title, 'fr')], size: ['Plus lourds', (a, b) => b.size - a.size], long: ['Plus longs', (a, b) => b.dur - a.dur] };
const inFilter = (f, k) => k === 'all' || (k === 'fav' ? f.fav : f.type === k);
function matches(o, q) { return !q || (q[0] === '@' ? norm(o.channel).includes(q.slice(1)) : norm(o.title + ' ' + o.channel + ' ' + o.id).includes(q)); }
function visible() { const q = norm(query.trim()); return files.filter(f => inFilter(f, prefs.filter) && matches(f, q)).sort((SORTS[prefs.sort] || SORTS.recent)[1]); }

function renderLibrary() {
  $('#view').innerHTML = `<div class="head"><h1>Bibliothèque</h1><span class="mut" id="lib-sum"></span></div>
    <div id="lib-resume"></div>
    <div class="tools" id="lib-tools"><div class="seg" id="lib-filters"></div>
      <label class="search">${icon('search')}<input type="search" id="lib-search" placeholder="Titre, ou @chaîne" aria-label="Rechercher" value="${esc(query)}"></label>
      <span class="grow"></span>
      <select id="lib-sort" aria-label="Trier">${Object.entries(SORTS).map(([k, v]) => `<option value="${k}" ${k === prefs.sort ? 'selected' : ''}>${v[0]}</option>`).join('')}</select>
      <button class="ico" id="lib-layout" data-act="layout" aria-label="Changer l'affichage"></button>
      <button class="btn quiet" id="lib-select" data-act="select-mode"></button></div>
    <div id="lib-items"></div><div id="lib-batch"></div>`;
  renderItems();
}

function renderItems() {
  if (!$('#lib-items')) return;
  const list = visible(), total = files.reduce((a, f) => a + f.size, 0), secs = files.reduce((a, f) => a + f.dur, 0);
  $('#lib-sum').textContent = files.length ? [plural(files.length, 'fichier'), size(total), secs ? longDur(secs) : ''].filter(Boolean).join(', ') : '';
  $('#lib-tools').hidden = !files.length;
  $('#lib-filters').innerHTML = FILTERS.map(([k, l]) => `<button data-act="filter" data-k="${k}" aria-pressed="${prefs.filter === k}">${l} <span class="mut num">${files.filter(f => inFilter(f, k)).length}</span></button>`).join('');
  $('#lib-layout').innerHTML = icon(prefs.layout === 'grid' ? 'list' : 'grid');
  $('#lib-select').textContent = selecting ? 'Terminer' : 'Sélectionner';
  const again = files.filter(started).sort((a, b) => b.posAt.localeCompare(a.posAt)).slice(0, 8);
  $('#lib-resume').innerHTML = again.length && !query && !selecting && prefs.filter === 'all' ? `<h2 class="row-title">Reprendre</h2><div class="shelf">${again.map(f =>
    `<button class="resume-card" data-act="play" data-path="${esc(f.path)}">${thumb(f, `<span class="prog"><i style="width:${ratio(f) * 100}%"></i></span>`)}<div><strong>${esc(f.title)}</strong><small>Reste ${longDur(Math.max(60, f.dur - f.pos))}</small></div></button>`).join('')}</div>` : '';
  const box = $('#lib-items');
  if (!files.length) box.innerHTML = `<div class="empty"><h2>Rien ici pour l'instant</h2><p>Copie un lien YouTube : un encart te proposera de le télécharger.<br>Tu peux aussi coller des liens dans la barre du haut.</p></div>`;
  else if (!list.length) box.innerHTML = `<div class="empty"><h2>Aucun résultat</h2><p>${prefs.filter === 'fav' && !query ? "Ajoute des favoris depuis le menu d'une vidéo." : 'Essaie un autre mot ou un autre filtre.'}</p></div>`;
  else if (prefs.layout === 'grid') box.innerHTML = `<div class="grid">${list.map(card).join('')}</div>`;
  else box.innerHTML = `<div class="rows">${list.map(line).join('')}</div>`;
  $('#lib-batch').innerHTML = selecting ? `<div class="batch"><span class="num">${plural(selected.size, 'sélectionné')}</span><button class="btn quiet" data-act="select-all">${selected.size === list.length ? 'Aucun' : 'Tout'}</button>
    <button class="btn" data-act="batch-fav" ${selected.size ? '' : 'disabled'}>Ajouter aux favoris</button><button class="btn danger" data-act="batch-del" ${selected.size ? '' : 'disabled'}>Supprimer</button></div>` : '';
}
const overlay = f => `${f.type === 'mp3' ? '<span class="kind">MP3</span>' : ''}${f.dur ? `<span class="time">${dur(f.dur)}</span>` : ''}${ratio(f) ? `<span class="prog"><i style="width:${ratio(f) >= .95 ? 100 : ratio(f) * 100}%"></i></span>` : ''}<span class="go">${icon('play')}</span>`;
const pick = f => selecting ? `<input type="checkbox" class="pick" data-path="${esc(f.path)}" aria-label="Sélectionner" ${selected.has(f.path) ? 'checked' : ''}>` : '';
const facts = f => [f.channel, size(f.size), date(f.date)].filter(Boolean).map(esc).join(', ');
const more = f => `<button class="ico" data-act="menu" data-path="${esc(f.path)}" aria-label="Actions">${icon('more')}</button>`;
const card = f => `<article class="card ${selected.has(f.path) ? 'sel' : ''}" data-ctx="${esc(f.path)}">${pick(f)}${thumb(f, overlay(f), 'button', `data-act="play" data-path="${esc(f.path)}" aria-label="Lire ${esc(f.title)}"`)}
  <div class="meta"><div><h3 title="${esc(f.title)}">${esc(f.title)}</h3><p>${f.fav ? '<span class="fav">★</span> ' : ''}${facts(f)}</p></div>${more(f)}</div></article>`;
const line = f => `<div class="line" data-ctx="${esc(f.path)}">${pick(f).replace('class="pick"', '')}${thumb(f, overlay(f), 'button', `data-act="play" data-path="${esc(f.path)}" aria-label="Lire ${esc(f.title)}"`)}
  <div class="txt"><strong title="${esc(f.title)}">${esc(f.title)}</strong><span>${f.fav ? '★ ' : ''}${facts(f)}</span></div>${more(f)}</div>`;

/* ------------------------------------------------------------------------- Téléchargements */
function renderDownloads() {
  const j = state.job, q = state.queue, e = state.errors;
  $('#view').innerHTML = `<div class="head"><h1>Téléchargements</h1></div>
    ${j ? `<div class="now">${thumb(j)}<div><h2>${esc(j.title || j.url)}</h2><div class="track"><i id="job-bar"></i></div><div class="facts" id="job-facts"></div></div><button class="btn" data-act="stop">Annuler</button></div>` : ''}
    ${q.length ? `<div class="block"><header><h2>À suivre</h2><span class="mut num">${q.length}</span><span class="grow"></span><button class="btn quiet" data-act="queue-clear">Vider la file</button></header><div class="rows">${q.map((x, i) =>
      `<div class="line">${thumb(x)}<div class="txt"><strong>${esc(x.title || x.url)}</strong><span>${kind(x.type)}, ${esc(qLabel(x.type, x.quality))}</span></div>${i ? `<button class="btn quiet" data-act="queue-first" data-uid="${x.uid}">Passer en premier</button>` : ''}<button class="ico" data-act="queue-remove" data-uid="${x.uid}" aria-label="Retirer de la file">${icon('x')}</button></div>`).join('')}</div></div>` : ''}
    ${e.length ? `<div class="block"><header><h2>Échecs</h2><span class="mut num">${e.length}</span><span class="grow"></span><button class="btn quiet" data-act="err-clear">Effacer</button><button class="btn" data-act="err-retry" data-key="*">Tout réessayer</button></header><div class="rows">${e.map(x =>
      `<div class="line">${thumb(x)}<div class="txt"><strong>${esc(x.title || x.url)}</strong><span class="why">${esc(x.reason)}</span></div>${x.kind === 'age' ? '<button class="btn" data-act="login">Me connecter</button>' : ''}<button class="btn" data-act="err-retry" data-key="${esc(x.key)}">Réessayer</button><button class="ico" data-act="err-remove" data-key="${esc(x.key)}" aria-label="Retirer">${icon('x')}</button></div>`).join('')}</div></div>` : ''}
    ${!j && !q.length && !e.length ? `<div class="empty"><h2>Aucun téléchargement en cours</h2><p>Copie des liens YouTube n'importe où dans Windows, ou colle-les dans la barre du haut.</p></div>` : ''}`;
  updateJob();
}
/* Entre deux réponses du serveur, la barre continue d'avancer selon le temps restant annoncé. */
let bar = null;
const jobPercent = () => {
  const dt = (performance.now() - bar.at) / 1000;
  return bar.shown = Math.max(bar.shown, Math.min(99.5, bar.p + (100 - bar.p) * Math.min(dt, 2) / Math.max(bar.eta, dt, .5)));
};
function updateJob() {
  const j = state?.job; if (!j) { bar = null; return; }
  const run = j.key;
  bar = { run, p: j.percent, eta: j.etaSec || 0, at: performance.now(), shown: bar && bar.run === run && j.percent > bar.shown - 5 ? bar.shown : 0 };
  drawJob();
  const facts = $('#job-facts'); if (!facts) return;
  facts.innerHTML = `<b id="job-num">${Math.floor(bar.shown)} %</b><span>${esc(j.stage)}</span>${j.eta ? `<span>Reste ${esc(j.eta)}</span>` : ''}${j.speed ? `<span>${esc(j.speed)}</span>` : ''}${j.size ? `<span>${esc(j.size)}</span>` : ''}<span>${kind(j.type)}, ${esc(qLabel(j.type, j.quality))}</span>`;
}
function drawJob() {
  if (!bar) return;
  const p = jobPercent(), n = Math.floor(p) + ' %', eta = state?.job?.eta;
  for (const id of ['#job-bar', '#mini-bar']) { const b = $(id); if (b) b.style.width = p.toFixed(2) + '%'; }
  const num = $('#job-num'), mini = $('#mini-num');
  if (num) num.textContent = n;
  if (mini) mini.textContent = n + (eta ? ', reste ' + eta : '');
  document.title = n + ' · YouDlp';
}
setInterval(drawJob, 200);

/* ------------------------------------------------------------------------------ Historique */
function renderHistory() {
  histLimit = 100;
  $('#view').innerHTML = `<div class="head"><h1>Historique</h1><span class="mut">${hist.length ? plural(hist.length, 'téléchargement') : ''}</span></div>
    ${hist.length ? `<div class="tools"><label class="search">${icon('search')}<input type="search" id="hist-search" placeholder="Titre, ou @chaîne" aria-label="Rechercher" value="${esc(query)}"></label><span class="grow"></span><button class="btn quiet" data-act="hist-clear">Effacer l'historique</button></div>` : ''}<div id="hist-items"></div>`;
  renderHistItems();
}
function renderHistItems() {
  if (!$('#hist-items')) return;
  const q = norm(query.trim()), list = hist.filter(h => matches(h, q));
  $('#hist-items').innerHTML = !hist.length ? `<div class="empty"><h2>Historique vide</h2><p>Chaque téléchargement terminé sera noté ici, même si tu supprimes le fichier.</p></div>`
    : !list.length ? '<div class="empty"><h2>Aucun résultat</h2></div>'
      : `<div class="rows">${list.slice(0, histLimit).map(h => `<div class="line">${thumb(h)}<div class="txt"><strong>${esc(h.title)}</strong><span>${[kind(h.type), h.channel, dur(h.dur), date(h.date)].filter(Boolean).map(esc).join(', ')}</span></div>
        ${h.exists ? `<button class="btn" data-act="play" data-path="${esc(h.path)}">Lire</button>` : h.url ? `<button class="btn" data-act="redo" data-key="${esc(h.key)}">Retélécharger</button>` : ''}<button class="ico" data-act="hist-remove" data-key="${esc(h.key)}" aria-label="Retirer de l'historique">${icon('x')}</button></div>`).join('')}</div>
      ${list.length > histLimit ? `<div class="empty" style="padding:20px"><button class="btn" data-act="hist-more">Afficher la suite</button></div>` : ''}`;
}

/* -------------------------------------------------------------------------------- Réglages */
const options = (l, v) => l.map(([k, t]) => `<option value="${k}" ${k === String(v) ? 'selected' : ''}>${t}</option>`).join('');
const sw = (k, label, hint) => `<div class="opt"><div><label for="s-${k}">${label}</label>${hint ? `<small>${hint}</small>` : ''}</div><input type="checkbox" class="switch" role="switch" id="s-${k}" data-set="${k}" ${+cfg[k] ? 'checked' : ''}></div>`;
async function renderSettings() {
  try { cfg = await get('/api/settings'); } catch { }
  if (view !== 'reglages') return;
  const folder = (k, t, label) => `<div class="opt tall"><div><label for="s-${k}">${label}</label></div><input type="text" id="s-${k}" data-set="${k}" value="${esc(cfg[k])}" spellcheck="false"><button class="btn" data-act="pick-folder" data-type="${t}">Parcourir</button><button class="btn quiet" data-act="open-folder" data-type="${t}">Ouvrir</button></div>`;
  $('#view').innerHTML = `<div class="settings"><div class="head"><h1>Réglages</h1></div>
    <section><h2>Général</h2><div class="rows">
      ${sw('startup', 'Lancer au démarrage de Windows', 'YouDlp attend discrètement dans la barre des tâches.')}
      ${sw('clipboardMonitor', 'Détecter les liens copiés', "Affiche l'encart dès que tu copies un lien YouTube.")}
      <div class="opt"><div><label for="s-autoClosePopup">Durée de l'encart</label><small>En secondes. 0 pour le garder jusqu'à ta réponse.</small></div><input type="number" id="s-autoClosePopup" data-set="autoClosePopup" min="0" max="60" value="${+cfg.autoClosePopup}"></div>
      ${sw('popupKeys', "Flèches du clavier dans l'encart", "← vidéo, → audio, ↓ personnaliser. Pendant l'affichage, ces touches sont réservées à l'encart.")}
      ${sw('notifications', 'Notifications Windows', 'À la fin ou en cas d’échec d’un téléchargement.')}
    </div></section>
    <section><h2>Apparence</h2><div class="rows">
      <div class="opt tall"><div class="lab">Thème</div><div class="themes">${THEMES.map(([k, l]) => `<button data-act="theme" data-k="${k}" aria-pressed="${cfg.theme === k}"><span class="prev" data-theme="${k}"></span>${l}</button>`).join('')}</div></div>
      <div class="opt"><div class="lab">Couleur</div><div class="dots">${ACCENTS.map(([k, l]) => `<button data-act="accent" data-k="${k}" data-accent="${k}" title="${l}" aria-label="${l}" aria-pressed="${cfg.accent === k}"></button>`).join('')}</div></div>
    </div></section>
    <section><h2>Téléchargement</h2><div class="rows">
      <div class="opt"><div><label for="s-quality">Qualité vidéo par défaut</label></div><select id="s-quality" data-set="quality">${options(VIDEO_Q, cfg.quality)}</select></div>
      <div class="opt"><div><label for="s-audioQuality">Qualité audio par défaut</label></div><select id="s-audioQuality" data-set="audioQuality">${options(AUDIO_Q, cfg.audioQuality)}</select></div>
      <div class="opt"><div><label for="s-audioLang">Langue préférée</label><small>Pour les vidéos proposées avec plusieurs doublages.</small></div><select id="s-audioLang" data-set="audioLang">${options([['fr', 'Français'], ['original', 'Version originale'], ['en', 'Anglais'], ['es', 'Espagnol'], ['de', 'Allemand']], cfg.audioLang)}</select></div>
      ${sw('sponsorBlock', 'Retirer les passages sponsorisés', 'Coupe aussi les intros et les rappels, grâce à SponsorBlock.')}
      ${folder('pathMP4', 'mp4', 'Dossier des vidéos')}${folder('pathMP3', 'mp3', 'Dossier des musiques')}
      <div class="opt tall"><div><label for="s-syncFile">Fichier partagé avec le téléphone</label><small>Facultatif. Les liens écrits dans ce fichier texte sont téléchargés puis effacés.</small></div><input type="text" id="s-syncFile" data-set="syncFile" value="${esc(cfg.syncFile)}" placeholder="C:\\Chemin\\vers\\DOWNLOAD.txt" spellcheck="false"></div>
    </div></section>
    <section><h2>Mises à jour</h2><div class="rows">
      <div class="opt"><div id="eng-row"></div><div id="eng-btn"></div></div>
      ${sw('autoUpdate', 'Mettre à jour automatiquement', 'Chaque jour, en silence. Jamais pendant un téléchargement ou une lecture.')}
    </div></section>
    <section><h2>Compte YouTube</h2><div class="rows">
      <div class="opt"><div><div class="lab">${cfg.cookies ? 'Connecté' : 'Non connecté'}</div><small>${cfg.cookies ? 'Session enregistrée ' + date(cfg.cookies) + ', uniquement sur ce PC.' : "Utile seulement si YouTube bloque les téléchargements ou pour les vidéos avec limite d'âge."}</small></div>${cfg.cookies ? '<button class="btn quiet" data-act="logout">Oublier</button>' : ''}<button class="btn" data-act="login">${cfg.cookies ? 'Reconnecter' : 'Me connecter'}</button></div>
    </div></section></div>`;
  $('#view').style.setProperty('--pick', getComputedStyle(document.documentElement).getPropertyValue('--acc'));
  updateEngineRow();
}
function updateEngineRow() {
  const r = $('#eng-row'), e = state.engine; if (!r) return;
  const c = e.checked ? `Dernière vérification ${date(e.checked)} à ${e.checked.slice(8, 10)}:${e.checked.slice(10, 12)}.` : 'Pas encore vérifié.';
  r.innerHTML = `<div class="lab">YouDlp ${esc(state.version)}, yt-dlp ${esc(e.ytdlp || 'en cours d’installation')}</div><small>${e.running ? esc(e.text) + '…' : e.phase === 'error' ? esc(e.text) : e.appReady ? `La version ${esc(e.latest)} est prête.` : c}</small>`;
  $('#eng-btn').innerHTML = e.appReady && !e.running ? '<button class="btn primary" data-act="install-app">Installer maintenant</button>' : `<button class="btn" data-act="update" ${e.running ? 'disabled' : ''}>${e.running ? 'En cours' : 'Vérifier'}</button>`;
}
function applyLook() {
  const d = document.documentElement.dataset; d.theme = cfg.theme || 'system'; d.accent = cfg.accent || 'coral';
  try { localStorage.setItem('youdlp_look', JSON.stringify({ theme: d.theme, accent: d.accent })); } catch { }
}
async function set(patch) {
  try { cfg = await post('/api/savesettings', patch); applyLook(); return true; } catch { toast("Réglage non enregistré : l'application ne répond pas."); return false; }
}
document.addEventListener('change', async e => {
  const el = e.target, k = el.dataset.set;
  if (k) {
    const v = el.type === 'checkbox' ? +el.checked : el.type === 'number' ? Math.min(60, Math.max(0, Math.round(+el.value || 0))) : el.value.trim();
    if (await set({ [k]: v })) {
      if (el.type === 'checkbox') el.checked = !!+cfg[k];
      else if (String(cfg[k]) !== String(v)) { toast('Valeur refusée. Indique un chemin complet, par exemple C:\\Vidéos.'); el.value = cfg[k]; }
      else el.value = cfg[k];
    } else if (el.type === 'checkbox') el.checked = !el.checked;
  } else if (el.id === 'lib-sort') { prefs.sort = el.value; savePrefs(); renderItems(); }
  else if (el.dataset.path && el.type === 'checkbox') { el.checked ? selected.add(el.dataset.path) : selected.delete(el.dataset.path); renderItems(); }
  else if (el.dataset.c) composerChange(el);
});

/* -------------------------------------------------------------------------------- Lecteurs */
const audio = $('#audio'), video = $('#video'), player = $('#player');
const now = { audio: null, video: null };
const SPEEDS = [1, 1.25, 1.5, 1.75, 2, .75];

function play(path) {
  const f = files.find(x => x.path === path) || hist.find(x => x.path === path && x.exists);
  if (!f) return toast('Ce fichier a été déplacé ou supprimé.');
  start(f.type === 'mp3' ? 'audio' : 'video', f);
}
function start(which, f) {
  const el = which === 'audio' ? audio : video;
  if (now[which]) remember(which, true);
  (which === 'audio' ? video : audio).pause();
  now[which] = f;
  /* Le compteur évite qu'une réponse tardive de l'ancien média repositionne le nouveau */
  const from = ratio(f) >= .95 ? 0 : f.pos > 5 ? f.pos : 0, src = '/api/media?file=' + encodeURIComponent(f.path);
  el.src = src;
  el.addEventListener('loadedmetadata', () => {
    if (now[which] !== f) return;
    if (from && from < el.duration - 3) { el.currentTime = from; if (which === 'video') offerRestart(from); }
    el.playbackRate = prefs.speed[which] || 1;
  }, { once: true });
  el.volume = prefs.volume / 100;
  el.play().catch(() => { });
  $$(`[data-for=${which}]`).forEach(b => b.textContent = String(prefs.speed[which] || 1).replace('.', ',') + '×');
  if (which === 'audio') {
    $('#audio-bar').hidden = false; document.body.classList.add('has-bar');
    $('#ab-title').textContent = f.title; $('#ab-sub').textContent = f.channel || '';
    if (f.id) $('#ab-cover').src = `https://i.ytimg.com/vi/${f.id}/mqdefault.jpg`; else $('#ab-cover').removeAttribute('src');
    $('#ab-vol').value = prefs.volume;
    if ('mediaSession' in navigator) navigator.mediaSession.metadata = new MediaMetadata({ title: f.title, artist: f.channel || '', artwork: f.id ? [{ src: `https://i.ytimg.com/vi/${f.id}/mqdefault.jpg` }] : [] });
  } else {
    $('#pl-title').textContent = f.title; $('#pl-sub').textContent = [f.channel, date(f.date)].filter(Boolean).join(', ');
    $('#pl-resume').hidden = $('#pl-broken').hidden = true; $('#v-pip').hidden = !document.pictureInPictureEnabled;
    if (!player.open) player.showModal();
    video.focus();
  }
}
function offerRestart(t) {
  const r = $('#pl-resume'); r.innerHTML = `Reprise à ${dur(t)} <button class="btn" data-act="restart">Reprendre au début</button>`; r.hidden = false;
  clearTimeout(offerRestart.t); offerRestart.t = setTimeout(() => r.hidden = true, 7000);
}
/* La position est gardée par l'application : elle survit au changement de navigateur et au redémarrage */
const lastSaved = {};
function remember(which, force) {
  const f = now[which], el = which === 'audio' ? audio : video;
  if (!f || !el.duration || el.readyState < 1) return;
  const t = el.ended ? el.duration : el.currentTime;
  if (!force && Math.abs(t - (lastSaved[which] || 0)) < 5) return;
  lastSaved[which] = t; f.pos = t; f.dur = f.dur || el.duration; f.posAt = stamp();
  const lib = files.find(x => x.path === f.path); if (lib && lib !== f) Object.assign(lib, { pos: t, dur: lib.dur || el.duration, posAt: f.posAt });
  const body = JSON.stringify({ path: f.path, t, d: el.duration });
  if (!navigator.sendBeacon?.('/api/position', body)) fetch('/api/position', { method: 'POST', body, keepalive: true }).catch(() => { });
}
const stamp = () => { const d = new Date(); return [d.getFullYear(), d.getMonth() + 1, d.getDate(), d.getHours(), d.getMinutes(), d.getSeconds()].map(x => String(x).padStart(2, '0')).join(''); };
for (const which of ['audio', 'video']) {
  const el = which === 'audio' ? audio : video;
  el.addEventListener('timeupdate', () => remember(which));
  el.addEventListener('pause', () => remember(which, true));
  el.addEventListener('seeked', () => remember(which, true));
  el.addEventListener('ended', () => { remember(which, true); if (which === 'audio') step('audio', 1); });
  el.addEventListener('volumechange', () => { if (which === 'video' && !el.muted) { prefs.volume = Math.round(el.volume * 100); savePrefs(); } });
}
addEventListener('pagehide', () => { remember('audio', true); remember('video', true); });
video.addEventListener('error', () => { if (now.video) $('#pl-broken').hidden = false; });
audio.addEventListener('error', () => { if (now.audio) toast('Lecture impossible : fichier illisible ou déplacé.'); });
player.addEventListener('close', () => {
  remember('video', true); now.video = null; video.pause(); video.removeAttribute('src'); video.load();
  if (document.pictureInPictureElement) document.exitPictureInPicture().catch(() => { });
  if (view === 'bibliotheque') renderItems();
});
function step(which, d) {
  const cur = now[which], list = visible().filter(f => (f.type === 'mp3') === (which === 'audio')), i = list.findIndex(f => f.path === cur?.path), n = list[i + d];
  if (n) start(which, n);
}
const syncAudio = () => {
  $('#ab-play').setAttribute('href', audio.paused ? '#i-play' : '#i-pause');
  $('#ab-now').textContent = dur(audio.currentTime) || '0:00'; $('#ab-dur').textContent = dur(audio.duration) || '0:00';
  if (audio.duration && !syncAudio.drag) $('#ab-range').value = audio.currentTime / audio.duration * 1000;
};
['timeupdate', 'play', 'pause', 'loadedmetadata'].forEach(e => audio.addEventListener(e, syncAudio));
$('#ab-range').addEventListener('input', e => { syncAudio.drag = true; $('#ab-now').textContent = dur(e.target.value / 1000 * audio.duration) || '0:00'; });
$('#ab-range').addEventListener('change', e => { audio.currentTime = e.target.value / 1000 * audio.duration; syncAudio.drag = false; });
$('#ab-vol').addEventListener('input', e => { prefs.volume = +e.target.value; audio.volume = prefs.volume / 100; savePrefs(); });
if ('mediaSession' in navigator) {
  const m = navigator.mediaSession;
  m.setActionHandler('previoustrack', () => step(now.video ? 'video' : 'audio', -1)); m.setActionHandler('nexttrack', () => step(now.video ? 'video' : 'audio', 1));
}

/* ------------------------------------------------------------------- Ajout de plusieurs liens */
const composer = $('#composer');
let C = null;
async function analyze(text) {
  text = text.trim(); if (!text) return $('#add-input').focus();
  if (!/^https?:\/\//i.test(text) && /^[\w-]+(\.[\w-]+)+\/\S/.test(text)) text = 'https://' + text;
  try {
    const r = await post('/api/analyze', { text });
    if (!r.videos.length && !r.playlists.length && !r.others.length) return toast('Aucun lien reconnu dans ce texte.');
    $('#add-input').value = ''; grow(); openComposer(r);
  } catch { toast("L'application ne répond pas."); }
}
async function openPending() { state.pending = false; try { const r = await get('/api/pending'); if (r) openComposer(r); } catch { } }

function openComposer(r) {
  C = { items: [], lists: [], dups: r.dups, type: prefs.type === 'mp3' ? 'mp3' : 'mp4', each: false, sb: !!+cfg.sponsorBlock, q: { mp4: String(cfg.quality || '1080'), mp3: String(cfg.audioQuality || '192k') } };
  const add = v => C.items.push({ on: true, touched: false, type: C.type, q: { ...C.q }, dur: 0, ...v, known: { mp4: v.mp4, mp3: v.mp3 } });
  r.videos.forEach(add); r.others.forEach(add);
  C.lists = r.playlists.map(p => ({ ...p, state: 'idle', title: '' }));
  /* Un lien de playlist seul est ouvert d'office ; depuis une vidéo, on demande */
  C.lists.filter(l => !l.video).forEach(loadList);
  drawComposer();
  if (!composer.open) composer.showModal();
  fillTitles();
}
async function fillTitles() {
  const me = C, todo = C.items.filter(i => i.id && !i.title);
  await Promise.all([0, 1, 2, 3].map(async () => {
    for (let i; (i = todo.shift()) && C === me;) { try { const t = await get('/api/title?id=' + i.id); i.title = t.title; i.channel = t.author; i.dead = !t.title; } catch { } if (C === me) drawComposer(); }
  }));
}
async function loadList(l) {
  const me = C; l.state = 'loading'; drawComposer();
  try {
    const r = await get('/api/playlist?list=' + l.list); if (C !== me) return;
    if (r.error || !r.entries) { l.state = 'error'; l.error = r.error || 'Playlist illisible.'; }
    else {
      l.state = 'done'; l.title = r.title; l.gone = r.entries.filter(e => e.gone).length;
      for (const e of r.entries) {
        if (e.gone) continue;
        const same = C.items.find(i => i.id === e.id);
        if (same) { if (same.from) C.dups++; same.from ??= l.list; same.dur ||= e.dur; same.title ||= e.title; same.channel ||= e.channel; continue; }
        C.items.push({ on: true, touched: false, type: C.type, q: { ...C.q }, id: e.id, url: 'https://www.youtube.com/watch?v=' + e.id, title: e.title, channel: e.channel, dur: e.dur, from: l.list, known: { mp4: e.mp4, mp3: e.mp3 } });
      }
    }
  } catch { if (C !== me) return; l.state = 'error'; l.error = 'Playlist illisible.'; }
  drawComposer();
}
const cType = i => C.each ? i.type : C.type;
const cQual = i => C.each ? i.q[i.type] : C.q[C.type];
const cKnown = i => i.known[cType(i)] || '';
const cLocked = i => ['queued', 'busy'].includes(cKnown(i));
/* Déjà téléchargé : décoché d'office. Le recocher demande explicitement un nouveau fichier. */
const cOn = i => !cLocked(i) && (i.touched ? i.on : cKnown(i) !== 'have');

function drawComposer() {
  if (!C) return;
  const top = $('.c-list', composer)?.scrollTop || 0, focus = document.activeElement?.dataset?.fid;
  const on = C.items.filter(cOn), secs = on.reduce((a, i) => a + (i.dur || 0), 0), loading = C.lists.some(l => l.state === 'loading');
  const have = C.items.filter(i => cKnown(i) === 'have').length;
  const notes = [C.dups && plural(C.dups, 'doublon retiré', 'doublons retirés'), have && plural(have, 'déjà téléchargée', 'déjà téléchargées')].filter(Boolean).join(', ');
  const row = i => { const n = C.items.indexOf(i), k = cKnown(i), t = cType(i);
    return `<div class="line ${cOn(i) ? '' : 'off'}"><input type="checkbox" data-c="on" data-n="${n}" data-fid="on${n}" aria-label="Télécharger ${esc(i.title || i.url)}" ${cOn(i) ? 'checked' : ''} ${cLocked(i) ? 'disabled' : ''}>${thumb({ ...i, type: t }, i.dur ? `<span class="time">${dur(i.dur)}</span>` : '')}
      <div class="txt"><strong>${esc(i.title || i.url)}</strong><span>${esc(i.dead ? 'Titre introuvable, la vidéo est peut-être indisponible' : i.channel || '')}</span></div>
      ${k ? `<span class="tag ok">${k === 'have' ? (i.touched && i.on ? 'Sera remplacée' : 'Déjà téléchargée') : k === 'busy' ? 'En cours' : 'Déjà en file'}</span>` : ''}
      ${C.each ? `<select data-c="type" data-n="${n}" data-fid="t${n}" aria-label="Format"><option value="mp4" ${t === 'mp4' ? 'selected' : ''}>MP4</option><option value="mp3" ${t === 'mp3' ? 'selected' : ''}>MP3</option></select><select data-c="q" data-n="${n}" data-fid="q${n}" aria-label="Qualité">${options(t === 'mp3' ? AUDIO_Q : VIDEO_Q, i.q[t])}</select>` : ''}</div>`; };
  const group = l => {
    const mine = C.items.filter(i => i.from === l.list);
    if (l.state === 'idle') return `<div class="c-group"><span>Cette vidéo fait partie d'une playlist</span><button class="btn" data-act="c-list" data-list="${esc(l.list)}">Ajouter toute la playlist</button></div>`;
    if (l.state === 'loading') return `<div class="c-group"><span>Lecture de la playlist…</span></div>`;
    if (l.state === 'error') return `<div class="c-group"><span title="${esc(l.error)}">${esc(l.error)}</span><button class="btn" data-act="c-list" data-list="${esc(l.list)}">Réessayer</button></div>`;
    return `<div class="c-group"><span>${esc(l.title)}, ${plural(mine.length, 'vidéo')}${l.gone ? `, ${plural(l.gone, 'indisponible')}` : ''}</span><button class="btn quiet" data-act="c-all" data-list="${esc(l.list)}">${mine.some(cOn) ? 'Tout décocher' : 'Tout cocher'}</button></div>` + mine.map(row).join('');
  };
  composer.innerHTML = `<div class="c-head"><div><h2>${C.items.length === 1 && !C.lists.length ? 'Télécharger cette vidéo' : 'Télécharger ' + plural(C.items.length, 'vidéo')}</h2><p class="mut">${notes || 'Choisis le format et la qualité.'}</p></div><button class="ico" data-act="close-dialog" aria-label="Fermer">${icon('x')}</button></div>
    <div class="c-opts">${C.each ? '' : `<div class="seg"><button data-act="c-type" data-k="mp4" data-fid="mp4" aria-pressed="${C.type === 'mp4'}">Vidéo MP4</button><button data-act="c-type" data-k="mp3" data-fid="mp3" aria-pressed="${C.type === 'mp3'}">Audio MP3</button></div>
      <select data-c="allq" data-fid="allq" aria-label="Qualité">${options(C.type === 'mp3' ? AUDIO_Q : VIDEO_Q, C.q[C.type])}</select>`}
      ${C.items.length > 1 ? `<label class="check"><input type="checkbox" class="switch" data-c="each" data-fid="each" ${C.each ? 'checked' : ''}>Régler chaque vidéo</label>` : ''}
      <label class="check"><input type="checkbox" class="switch" data-c="sb" data-fid="sb" ${C.sb ? 'checked' : ''}>Sans les passages sponsorisés</label></div>
    <div class="c-list">${C.items.filter(i => !i.from).map(row).join('')}${C.lists.map(group).join('')}</div>
    <div class="c-foot"><span class="mut num">${secs ? longDur(secs) : ''}</span><span class="grow"></span><button class="btn quiet" data-act="close-dialog">Annuler</button><button class="btn primary" data-act="c-go" data-fid="go" ${on.length && !loading ? '' : 'disabled'}>${loading ? 'Lecture de la playlist' : on.length > 1 ? `Télécharger les ${on.length}` : 'Télécharger'}</button></div>`;
  $('.c-list', composer).scrollTop = top;
  if (focus) $(`[data-fid="${focus}"]`, composer)?.focus();
}
function composerChange(el) {
  const i = C.items[el.dataset.n], c = el.dataset.c;
  if (c === 'on') { i.on = el.checked; i.touched = true; }
  if (c === 'type') i.type = el.value;
  if (c === 'q') i.q[i.type] = el.value;
  if (c === 'allq') C.q[C.type] = el.value;
  if (c === 'sb') C.sb = el.checked;
  if (c === 'each') { C.each = el.checked; if (C.each) C.items.forEach(x => { x.type = C.type; x.q = { ...C.q }; }); }
  drawComposer();
}
async function submitComposer() {
  const items = C.items.filter(cOn).map(i => ({ url: i.url, type: cType(i), title: i.title || '', quality: cQual(i), sb: +C.sb, force: +(cKnown(i) === 'have') }));
  try {
    const r = await post('/api/add', { items });
    prefs.type = C.type; savePrefs(); composer.close();
    toast(r.added ? plural(r.added, 'téléchargement ajouté', 'téléchargements ajoutés') + (r.known + r.have ? `, ${r.known + r.have} déjà là` : '') : 'Rien à ajouter, tout est déjà là.');
    location.hash = 'telechargements'; poll();
  } catch { toast("L'application ne répond pas."); }
}
composer.addEventListener('close', () => { C = null; });

const input = $('#add-input');
function grow() { input.style.height = 'auto'; input.style.height = Math.min(170, input.scrollHeight) + 'px'; }
input.addEventListener('input', grow);
input.addEventListener('keydown', e => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); analyze(input.value); } });
input.addEventListener('paste', e => { const t = e.clipboardData.getData('text'); if (/https?:\/\//i.test(t) && !input.value.trim()) { e.preventDefault(); analyze(t); } });
$('#add-form').addEventListener('submit', e => { e.preventDefault(); analyze(input.value); });
document.addEventListener('paste', e => { if (e.target.closest?.('input,textarea') || $('dialog[open]')) return; const t = e.clipboardData.getData('text'); if (/https?:\/\//i.test(t)) analyze(t); });
document.addEventListener('dragover', e => e.preventDefault());
document.addEventListener('drop', e => { e.preventDefault(); const t = e.dataTransfer.getData('text'); if (/https?:\/\//i.test(t)) analyze(t); });

/* ------------------------------------------------------------------ Menu, confirmation, copie */
const menu = $('#menu');
function openMenu(path, x, y) {
  const f = files.find(i => i.path === path); if (!f) return;
  const b = (a, l, c = '') => `<button role="menuitem" class="${c}" data-act="${a}" data-path="${esc(path)}">${l}</button>`;
  menu.innerHTML = b('play', started(f) ? `Reprendre à ${dur(f.pos)}` : 'Lire') + (ratio(f) ? b('replay', 'Lire depuis le début') : '') + b('external', 'Ouvrir avec le lecteur de Windows') + b('folder', 'Afficher dans le dossier') + '<hr>'
    + (f.id ? b('fav', f.fav ? 'Retirer des favoris' : 'Ajouter aux favoris') + b('copy', 'Copier le lien YouTube') + b('youtube', 'Voir sur YouTube') + '<hr>' : '') + b('delete', 'Supprimer', 'danger');
  menu.hidden = false;
  menu.style.left = Math.max(8, Math.min(x, innerWidth - menu.offsetWidth - 8)) + 'px'; menu.style.top = Math.max(8, Math.min(y, innerHeight - menu.offsetHeight - 8)) + 'px';
  $('button', menu).focus({ preventScroll: true });
}
document.addEventListener('contextmenu', e => { const c = e.target.closest('[data-ctx]'); if (c) { e.preventDefault(); openMenu(c.dataset.ctx, e.clientX, e.clientY); } });
addEventListener('scroll', () => menu.hidden = true, { passive: true });
menu.addEventListener('keydown', e => { const l = $$('button', menu), i = l.indexOf(document.activeElement); if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); l[(i + (e.key === 'ArrowDown' ? 1 : -1) + l.length) % l.length].focus(); } });

function ask(title, text, ok) {
  const d = $('#confirm');
  d.innerHTML = `<h2>${esc(title)}</h2><p>${esc(text)}</p><footer><button class="btn" value="">Annuler</button><button class="btn primary" value="ok">${esc(ok)}</button></footer>`;
  d.returnValue = ''; d.showModal();
  return new Promise(r => { $$('button', d).forEach(b => b.onclick = () => d.close(b.value)); d.addEventListener('close', () => r(d.returnValue === 'ok'), { once: true }); });
}
async function remove(paths) {
  const one = paths.length === 1 && files.find(f => f.path === paths[0]);
  if (!await ask(one ? 'Supprimer ce fichier ?' : `Supprimer ${paths.length} fichiers ?`, (one ? one.title + '. ' : '') + 'Tu pourras les retrouver dans la Corbeille de Windows.', 'Supprimer')) return;
  if (paths.includes(now.audio?.path)) closeAudio();
  const r = await act('delete_file', paths);
  toast(r.failed ? 'Certains fichiers sont utilisés par un autre programme.' : 'Envoyé à la Corbeille.');
}
async function copy(url) {
  await act('ignore_clipboard');
  try { await navigator.clipboard.writeText(url); toast('Lien copié.'); } catch { toast('Copie impossible dans ce navigateur.'); }
}
function closeAudio() { remember('audio', true); now.audio = null; audio.pause(); audio.removeAttribute('src'); audio.load(); $('#audio-bar').hidden = true; document.body.classList.remove('has-bar'); }

/* ---------------------------------------------------------------------------------- Actions */
const actions = {
  go: d => location.hash = d.to,
  filter: d => { prefs.filter = d.k; savePrefs(); renderItems(); },
  layout: () => { prefs.layout = prefs.layout === 'grid' ? 'list' : 'grid'; savePrefs(); renderItems(); },
  'select-mode': () => { selecting = !selecting; selected.clear(); renderItems(); },
  'select-all': () => { const l = visible(); if (selected.size === l.length) selected.clear(); else l.forEach(f => selected.add(f.path)); renderItems(); },
  'batch-fav': async () => { const ids = files.filter(f => selected.has(f.path) && f.id).map(f => f.id); await act('favorite', ids); selecting = false; selected.clear(); renderItems(); },
  'batch-del': async () => { await remove([...selected]); selecting = false; selected.clear(); renderItems(); },
  play: d => selecting && view === 'bibliotheque' ? (selected.has(d.path) ? selected.delete(d.path) : selected.add(d.path), renderItems()) : play(d.path),
  replay: d => { const f = files.find(x => x.path === d.path); f.pos = 0; play(d.path); },
  menu: (d, el) => { const r = el.getBoundingClientRect(); openMenu(d.path, r.right - 216, r.bottom + 4); },
  external: d => act('open_file', d.path), folder: d => act('open_folder', d.path),
  fav: d => { const f = files.find(x => x.path === d.path); act(f.fav ? 'unfavorite' : 'favorite', f.id); },
  copy: d => copy('https://www.youtube.com/watch?v=' + files.find(x => x.path === d.path).id),
  youtube: d => open('https://www.youtube.com/watch?v=' + files.find(x => x.path === d.path).id, '_blank', 'noopener'),
  delete: d => remove([d.path]),
  stop: async () => { if (await ask('Annuler ce téléchargement ?', state.job?.title || '', 'Annuler le téléchargement')) act('stop'); },
  'queue-remove': d => act('queue_remove', +d.uid), 'queue-first': d => act('queue_first', +d.uid),
  'queue-clear': async () => { if (await ask('Vider la file ?', 'Le téléchargement en cours continue.', 'Vider')) act('queue_clear'); },
  'err-retry': d => act('retry_error', d.key), 'err-remove': d => act('delete_error', d.key), 'err-clear': () => act('delete_error', '*'),
  redo: async d => { const h = hist.find(x => x.key === d.key); await post('/api/add', { items: [{ url: h.url, type: h.type, title: h.title }] }); toast('Ajouté à la file.'); poll(); },
  'hist-remove': d => act('history_remove', d.key), 'hist-more': () => { histLimit += 200; renderHistItems(); },
  'hist-clear': async () => { if (await ask("Effacer l'historique ?", 'Tes fichiers restent sur le disque, mais YouDlp ne saura plus quelles vidéos ont déjà été téléchargées.', 'Effacer')) act('history_remove', '*').then(renderHistory); },
  theme: async d => { if (await set({ theme: d.k })) renderSettings(); }, accent: async d => { if (await set({ accent: d.k })) renderSettings(); },
  'pick-folder': async d => { const k = d.type === 'mp3' ? 'pathMP3' : 'pathMP4'; toast('Choisis le dossier dans la fenêtre Windows.'); const r = await post('/api/pickfolder', { type: d.type }); if (r.path && await set({ [k]: r.path })) $('#s-' + k).value = cfg[k]; },
  'open-folder': d => act('open_folder', d.type),
  update: () => act('update'), 'install-app': () => { act('install_app'); toast('Installation, la page se reconnectera toute seule.'); },
  login: async () => { await act('youtube_auth'); toast('Connecte-toi dans la fenêtre qui s’ouvre, puis ferme-la.'); },
  logout: async () => { await act('youtube_logout'); renderSettings(); }, 'auth-retry': () => act('auth_retry'),
  'close-dialog': (d, el) => el.closest('dialog').close(),
  restart: () => { video.currentTime = 0; $('#pl-resume').hidden = true; },
  'v-prev': () => step('video', -1), 'v-next': () => step('video', 1),
  'v-pip': () => (document.pictureInPictureElement ? document.exitPictureInPicture() : video.requestPictureInPicture()).catch(() => toast('Indisponible pour cette vidéo.')),
  'pl-external': () => { video.pause(); act('open_file', now.video.path); }, 'pl-folder': () => act('open_folder', now.video.path),
  speed: (d, el) => { const s = SPEEDS[(SPEEDS.indexOf(prefs.speed[d.for]) + 1) % SPEEDS.length]; prefs.speed[d.for] = s; savePrefs(); (d.for === 'audio' ? audio : video).playbackRate = s; el.textContent = String(s).replace('.', ',') + '×'; },
  'a-toggle': () => audio.paused ? audio.play() : audio.pause(), 'a-back': () => audio.currentTime -= 15, 'a-fwd': () => audio.currentTime += 15,
  'a-prev': () => step('audio', -1), 'a-next': () => step('audio', 1), 'a-close': closeAudio, 'audio-reveal': () => { prefs.filter = 'mp3'; location.hash = 'bibliotheque'; renderItems(); },
  'c-type': d => { C.type = d.k; drawComposer(); }, 'c-go': submitComposer,
  'c-list': d => loadList(C.lists.find(l => l.list === d.list)),
  'c-all': d => { const m = C.items.filter(i => i.from === d.list), v = !m.some(cOn); m.forEach(i => { if (v && cKnown(i) === 'have') return; i.on = v; i.touched = true; }); drawComposer(); },
};
document.addEventListener('click', e => {
  const el = e.target.closest('[data-act]');
  if (!e.target.closest('#menu') || el) menu.hidden = true;
  if (e.target.tagName === 'DIALOG' && e.target.id !== 'confirm') return e.target.close();
  if (el && !el.disabled) actions[el.dataset.act]?.(el.dataset, el);
});
document.addEventListener('input', e => { if (e.target.id === 'lib-search') { query = e.target.value; renderItems(); } if (e.target.id === 'hist-search') { query = e.target.value; renderHistItems(); } });
document.addEventListener('keydown', e => {
  if (e.key === 'Escape') menu.hidden = true;
  if (e.target.closest?.('input,textarea,select') || e.ctrlKey || e.altKey || e.metaKey) return;
  if (player.open) {
    if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') { e.preventDefault(); video.currentTime += e.key === 'ArrowLeft' ? -10 : 10; }
    if (e.key === 'f') document.fullscreenElement ? document.exitFullscreen() : video.requestFullscreen();
    if (e.key === ' ' && e.target !== video && !e.target.closest('button')) { e.preventDefault(); video.paused ? video.play() : video.pause(); }
  } else if (!$('dialog[open]')) {
    if (e.key === '/') { e.preventDefault(); $('#lib-search, #hist-search')?.focus(); }
    if (e.key === ' ' && now.audio && !e.target.closest('button,a')) { e.preventDefault(); actions['a-toggle'](); }
  }
});

/* -------------------------------------------------------------------------------- Démarrage */
(async () => {
  try { cfg = await get('/api/settings'); applyLook(); } catch { }
  await poll();
  /* Positions enregistrées par l'ancienne version dans ce navigateur */
  for (const k of Object.keys(localStorage).filter(k => k.startsWith('youdlp_resume_'))) {
    const path = decodeURIComponent(k.slice(14)), t = parseFloat(localStorage.getItem(k)), f = files.find(x => x.path === path);
    if (f && t > 5 && !f.pos) { await post('/api/position', { path, t, d: f.dur }).catch(() => { }); f.pos = t; }
    localStorage.removeItem(k);
  }
  if (location.search) history.replaceState(null, '', location.pathname + location.hash);
  route();
})();
