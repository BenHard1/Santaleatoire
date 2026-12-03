/* Santaléatoire — front statique, aucune dépendance. */
(() => {
  'use strict';

  const CFG = window.SANTA_CONFIG || {};
  const $app = document.getElementById('app');
  const configured = Boolean(CFG.supabaseUrl && CFG.supabaseKey);

  // ------------------------------------------------------------------
  //  Utilitaires
  // ------------------------------------------------------------------
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const pick = (arr) => arr[Math.floor(Math.random() * arr.length)];
  const shuffle = (arr) => { const a = arr.slice(); for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; } return a; };
  const hashStr = (s) => { let h = 0; for (const c of String(s).toLowerCase()) h = (h * 31 + c.codePointAt(0)) >>> 0; return h; };
  const animalFor = (pseudo) => window.ANIMALS[hashStr(pseudo) % window.ANIMALS.length];
  const baseUrl = () => location.href.split('#')[0];
  const numOrNull = (v) => (v === '' || v == null ? null : Number(v));

  function budgetText(ev) {
    const { budget_min: a, budget_max: b } = ev;
    if (a != null && b != null) return `${a} – ${b} €`;
    if (b != null) return `jusqu'à ${b} €`;
    if (a != null) return `au moins ${a} €`;
    return 'libre';
  }
  function dateText(d) {
    if (!d) return null;
    const dt = new Date(d + 'T12:00:00');
    return dt.toLocaleDateString('fr-FR', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' });
  }

  function memeHTML(m, cls = '') {
    m = m || pick(window.MEMES);
    return `<figure class="meme wiggle ${cls}" style="background:${m.bg}" aria-label="${esc(m.top + ' ' + m.bottom)}">
      <div class="emoji" aria-hidden="true">${m.e}</div>
      <div class="cap">${esc(m.top)}</div>
      <div class="cap">${esc(m.bottom)}</div>
    </figure>`;
  }
  const memeByEmoji = (e) => window.MEMES.find((m) => m.e === e);

  let toastTimer;
  function toast(msg, isErr = false) {
    const t = document.getElementById('toast');
    t.textContent = msg;
    t.className = 'toast' + (isErr ? ' err' : '');
    t.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { t.hidden = true; }, isErr ? 6000 : 3500);
  }

  function confirmModal({ title, body, okLabel = 'Oui', okClass = '', meme }) {
    return new Promise((resolve) => {
      const m = document.getElementById('modal');
      m.innerHTML = `<div class="card" role="dialog" aria-modal="true" aria-labelledby="mtitle">
        ${meme ? memeHTML(meme, 'meme-mini') : ''}
        <h3 id="mtitle">${title}</h3>
        <p>${body}</p>
        <div class="btn-row">
          <button class="btn ${okClass}" data-ok>${okLabel}</button>
          <button class="btn white" data-cancel>Annuler</button>
        </div></div>`;
      m.hidden = false;
      const close = (v) => { m.hidden = true; m.innerHTML = ''; resolve(v); };
      m.querySelector('[data-ok]').onclick = () => close(true);
      m.querySelector('[data-cancel]').onclick = () => close(false);
      m.onclick = (e) => { if (e.target === m) close(false); };
      m.querySelector('[data-ok]').focus();
    });
  }

  function loading() {
    $app.innerHTML = `<div class="loader"><div class="spin">${pick(window.ANIMALS)}</div><p>${esc(pick(window.LOADINGS))}</p></div>`;
  }

  async function withBusy(btn, fn) {
    const label = btn.innerHTML;
    btn.disabled = true;
    btn.innerHTML = `<span class="spin-inline">${pick(window.ANIMALS)}</span> ${esc(pick(window.LOADINGS))}`;
    try { return await fn(); }
    catch (e) { toast(e.message, true); throw e; }
    finally { btn.disabled = false; btn.innerHTML = label; }
  }

  // ------------------------------------------------------------------
  //  API Supabase (fonctions RPC uniquement)
  // ------------------------------------------------------------------
  async function rpc(fn, args = {}) {
    if (!configured) throw new Error("Le site n'est pas encore branché à Supabase (config.js).");
    const headers = { 'Content-Type': 'application/json', apikey: CFG.supabaseKey };
    if (CFG.supabaseKey.startsWith('eyJ')) headers.Authorization = 'Bearer ' + CFG.supabaseKey;
    let res;
    try {
      res = await fetch(`${CFG.supabaseUrl.replace(/\/$/, '')}/rest/v1/rpc/${fn}`, { method: 'POST', headers, body: JSON.stringify(args) });
    } catch {
      throw new Error('Impossible de joindre le serveur. Un castor a dû ronger le câble.');
    }
    const data = await res.json().catch(() => null);
    if (!res.ok) throw new Error((data && data.message) || `Erreur ${res.status}`);
    return data;
  }

  // ------------------------------------------------------------------
  //  Liens mémorisés sur cet appareil
  // ------------------------------------------------------------------
  const STORE = 'santaleatoire:links';
  function savedLinks() {
    try { return JSON.parse(localStorage.getItem(STORE)) || []; } catch { return []; }
  }
  function saveLink(type, token, name) {
    try {
      const list = savedLinks().filter((l) => !(l.type === type && l.token === token));
      list.unshift({ type, token, name, at: Date.now() });
      localStorage.setItem(STORE, JSON.stringify(list.slice(0, 30)));
    } catch { /* stockage indisponible : tant pis */ }
  }
  function forgetLink(type, token) {
    try { localStorage.setItem(STORE, JSON.stringify(savedLinks().filter((l) => !(l.type === type && l.token === token)))); } catch { /* */ }
  }

  // ------------------------------------------------------------------
  //  Composants
  // ------------------------------------------------------------------
  function eventSummary(ev) {
    const date = dateText(ev.event_date);
    return `<div class="stats">
      <span class="stat">💸 Budget : <b>${esc(budgetText(ev))}</b></span>
      ${date ? `<span class="stat">📅 <b>${esc(date)}</b></span>` : ''}
      <span class="stat">👥 <b>${ev.participant_count}</b> participant${ev.participant_count > 1 ? 's' : ''}</span>
      <span class="stat">🧑‍✈️ Orga : <b>${esc(ev.admin_pseudo)}</b></span>
    </div>
    ${ev.description ? `<p style="white-space:pre-wrap;margin-top:12px">${esc(ev.description)}</p>` : ''}`;
  }

  function statusBadge(ev) {
    return ev.status === 'drawn' ? '<span class="badge drawn">Tirage fait</span>' : '<span class="badge open">Inscriptions ouvertes</span>';
  }

  function notFound(msg) {
    $app.innerHTML = `<div class="card center" style="max-width:520px;margin:30px auto">
      ${memeHTML({ e: '🦆', top: 'Ce lien', bottom: "n'existe pas. Coin.", bg: '#fff07a' }, 'meme-mini')}
      <h2>Oups</h2><p>${esc(msg)}</p>
      <div class="btn-row" style="justify-content:center"><a class="btn" href="#/">Accueil</a><a class="btn white" href="#/connexion">Me connecter</a></div>
    </div>`;
  }

  function configBanner() {
    return configured ? '' : `<div class="banner">🛠️ Mode démo : le site n'est pas encore relié à Supabase. Remplis <code>config.js</code> (voir README) pour que ça marche pour de vrai.</div>`;
  }

  // ------------------------------------------------------------------
  //  Page : accueil / création
  // ------------------------------------------------------------------
  function renderHome() {
    const words = shuffle(['wow', 'much secret', 'such aléatoire', 'very cadeau', 'no orga spy', 'many surprise', 'so budget', 'wow']);
    const pos = [[8, 10, '#ff4fa3'], [58, 6, '#3d7bff'], [2, 46, '#141414'], [62, 40, '#ff4fa3'], [10, 80, '#3d7bff'], [54, 84, '#141414'], [30, 2, '#8a2be2'], [36, 92, '#e05a00']];
    const saved = savedLinks();
    const wall = shuffle(window.MEMES).slice(0, 8);

    $app.innerHTML = `${configBanner()}
    <section class="hero">
      <div>
        <h1>Le Secret Santa où même <mark>l'orga</mark> ne sait rien.</h1>
        <p class="lead">Crée un tirage pour les potes, le taf ou la coloc. Chacun s'inscrit avec son mail et un pseudo, tu lances le tirage quand tout le monde est là, et chacun découvre sa cible dans son espace. L'orga voit qui participe, pas qui offre à qui.</p>
        <div class="btn-row"><a class="btn big pink" href="#create" data-scroll>Créer un Secret Santa</a><a class="btn white" href="#/connexion">Me connecter</a></div>
      </div>
      <div class="doge" aria-hidden="true">
        <div class="doge-animal">🐕</div>
        ${words.map((w, i) => `<span class="w" style="left:${pos[i][0]}%;top:${pos[i][1]}%;color:${pos[i][2]};transform:rotate(${(Math.random() * 24 - 12).toFixed(1)}deg)">${esc(w)}</span>`).join('')}
      </div>
    </section>

    ${saved.length ? `<section><div class="card yellow tilt-r"><h3>Sur cet appareil</h3><div class="device-list">
      ${saved.map((l) => `<a href="#/${l.type}/${esc(l.token)}"><span>${l.type === 'admin' ? '🧑‍✈️' : animalFor(l.name)} ${esc(l.name || 'Secret Santa')}</span><span class="muted">${l.type === 'admin' ? 'orga' : 'participant'}</span></a>`).join('')}
    </div></div></section>` : ''}

    <section class="grid grid-3 steps">
      <div class="card tilt-l"><div class="step-num">1.</div><h3>Tu crées</h3><p>Nom, budget, date, deux-trois mots. 30 secondes, même pour un paresseux 🦥.</p></div>
      <div class="card"><div class="step-num">2.</div><h3>Tu partages le lien</h3><p>Colle le lien d'invitation dans le groupe WhatsApp, Slack ou Discord. Chacun s'inscrit et note ses idées.</p></div>
      <div class="card tilt-r"><div class="step-num">3.</div><h3>Tu tires au sort</h3><p>Quand tu veux. Chacun découvre sa cible en se connectant. Toi, tu restes dans le noir 🦉.</p></div>
    </section>

    <section id="create" class="layout">
      <form class="card" id="create-form" novalidate>
        <h2>Nouveau Secret Santa</h2>
        <div class="error-box hidden" data-error></div>
        <div class="chips" role="group" aria-label="Type d'événement">
          ${[['🍻', 'Les potes'], ['💼', 'Le taf'], ['🏠', 'La coloc'], ['👵', 'La famille'], ['🎮', 'Le Discord']].map(([e, n]) => `<button type="button" class="chip" data-name="${esc(n)}">${e} ${esc(n)}</button>`).join('')}
        </div>
        <div class="field"><label for="c-name">Nom de l'événement</label><input id="c-name" name="name" type="text" maxlength="80" placeholder="ex : Secret Santa du 3e étage" required></div>
        <div class="row">
          <div class="field"><label for="c-pseudo">Ton pseudo</label><input id="c-pseudo" name="pseudo" type="text" maxlength="30" placeholder="ex : Capybara Zen" required></div>
          <div class="field"><label for="c-email">Ton mail</label><input id="c-email" name="email" type="email" maxlength="200" placeholder="toi@exemple.fr" required></div>
        </div>
        <div class="row">
          <div class="field"><label for="c-min">Budget min (€)</label><input id="c-min" name="bmin" type="number" min="0" step="1" placeholder="10"></div>
          <div class="field"><label for="c-max">Budget max (€)</label><input id="c-max" name="bmax" type="number" min="0" step="1" placeholder="20"></div>
        </div>
        <div class="field"><label for="c-date">Date de l'échange <span class="hint">(optionnel)</span></label><input id="c-date" name="date" type="date"></div>
        <div class="field"><label for="c-desc">Petit mot pour les participants <span class="hint">(optionnel : lieu, thème, règles…)</span></label><textarea id="c-desc" name="desc" maxlength="1000" placeholder="On fait l'échange à la soirée du 20, thème : objets inutiles mais magnifiques."></textarea></div>
        <div class="field"><label class="checkbox"><input type="checkbox" name="participate" checked> Je participe aussi au tirage</label></div>
        <button class="btn big" type="submit">Créer l'événement 🎉</button>
        <p class="hint" style="margin-top:12px">Pour revenir plus tard : « Me connecter » avec ce mail et ce pseudo. L'espace orga permet de gérer l'événement, jamais de voir le tirage.</p>
      </form>
      <div>
        ${memeHTML(window.MEMES[0], 'meme-side')}
        <div class="card lilac"><h3>Ce que l'orga voit (et ne voit pas)</h3>
          <p class="small">Le tirage est fait par le serveur, et l'espace orga ne l'affiche jamais : il montre qui participe, pas qui offre à qui. Chacun ne voit que sa propre cible, dans son espace.</p></div>
      </div>
    </section>

    <section>
      <div class="section-title"><h2>Le mur des memes</h2><span class="sticker">contenu hautement scientifique</span></div>
      <div class="meme-wall">${wall.map((m) => memeHTML(m)).join('')}</div>
    </section>`;

    $app.querySelector('[data-scroll]').addEventListener('click', (e) => { e.preventDefault(); document.getElementById('create').scrollIntoView({ behavior: 'smooth' }); document.getElementById('c-name').focus({ preventScroll: true }); });
    const form = document.getElementById('create-form');
    form.querySelectorAll('.chip').forEach((c) => c.addEventListener('click', () => {
      form.querySelectorAll('.chip').forEach((x) => x.classList.remove('on'));
      c.classList.add('on');
      form.name.value = `Secret Santa · ${c.dataset.name}`;
    }));
    form.addEventListener('submit', async (e) => {
      e.preventDefault();
      const errBox = form.querySelector('[data-error]');
      errBox.classList.add('hidden');
      const f = form.elements;
      const btn = form.querySelector('button[type=submit]');
      try {
        const r = await withBusy(btn, () => rpc('create_event', {
          p_name: f.name.value, p_admin_email: f.email.value, p_admin_pseudo: f.pseudo.value,
          p_description: f.desc.value, p_budget_min: numOrNull(f.bmin.value), p_budget_max: numOrNull(f.bmax.value),
          p_event_date: f.date.value || null, p_participate: f.participate.checked,
        }));
        saveLink('admin', r.admin_token, f.name.value.trim());
        if (r.me_token) saveLink('me', r.me_token, f.name.value.trim());
        sessionStorage.setItem('santaleatoire:fresh', r.admin_token);
        location.hash = `#/admin/${r.admin_token}`;
      } catch (err) {
        errBox.textContent = err.message;
        errBox.classList.remove('hidden');
      }
    });
  }

  // ------------------------------------------------------------------
  //  Page : connexion (mail + pseudo)
  // ------------------------------------------------------------------
  function renderLogin() {
    $app.innerHTML = `${configBanner()}<div class="layout" style="margin-top:10px">
      <div>
        <form class="card" id="login-form" novalidate>
          <h2>Mes Secret Santa</h2>
          <p>Ton mail et ton pseudo, et on te retrouve tous tes Secret Santa (en tant qu'orga ou participant).</p>
          <div class="error-box hidden" data-error></div>
          <div class="row">
            <div class="field"><label for="l-email">Mail</label><input id="l-email" name="email" type="email" required placeholder="toi@exemple.fr"></div>
            <div class="field"><label for="l-pseudo">Pseudo</label><input id="l-pseudo" name="pseudo" type="text" maxlength="30" required placeholder="ex : Capybara Zen"></div>
          </div>
          <button class="btn" type="submit">Me connecter 🦝</button>
        </form>
        <div id="login-result"></div>
      </div>
      ${memeHTML(memeByEmoji('🐿️'), 'meme-side')}
    </div>`;
    const form = document.getElementById('login-form');
    form.addEventListener('submit', async (e) => {
      e.preventDefault();
      const errBox = form.querySelector('[data-error]');
      errBox.classList.add('hidden');
      try {
        const list = await withBusy(form.querySelector('button'), () => rpc('login', { p_email: form.email.value, p_pseudo: form.pseudo.value }));
        list.slice().reverse().forEach((l) => saveLink(l.role, l.token, l.name));
        if (list.length === 1) { location.hash = `#/${list[0].role}/${list[0].token}`; return; }
        document.getElementById('login-result').innerHTML = `<div class="card yellow"><h3>Tes Secret Santa</h3><div class="device-list">
          ${list.map((l) => `<a href="#/${l.role}/${esc(l.token)}"><span>${l.role === 'admin' ? '🧑‍✈️' : '🎁'} ${esc(l.name)}${l.status === 'drawn' ? ' · tirage fait' : ''}</span><span class="muted">${l.role === 'admin' ? 'orga' : 'participant'}</span></a>`).join('')}
        </div></div>`;
      } catch (err) {
        errBox.textContent = err.message;
        errBox.classList.remove('hidden');
      }
    });
  }

  // ------------------------------------------------------------------
  //  Page : rejoindre
  // ------------------------------------------------------------------
  async function renderJoin(code) {
    loading();
    let ev;
    try { ev = await rpc('get_event', { p_code: code }); } catch (e) { return notFound(e.message); }
    const open = ev.status === 'open';
    $app.innerHTML = `${configBanner()}<div class="layout">
      <div>
        <div class="card">
          <div class="section-title"><h2>${esc(ev.name)}</h2>${statusBadge(ev)}</div>
          <p><b>${esc(ev.admin_pseudo)}</b> t'invite à son Secret Santa.</p>
          ${eventSummary(ev)}
          ${ev.pseudos.length ? `<h3 style="margin-top:18px">Déjà dans la place</h3><div class="chips">${ev.pseudos.map((p) => `<span class="tag">${animalFor(p)} ${esc(p)}</span>`).join('')}</div>` : ''}
        </div>
        ${open ? `<form class="card lime tilt-l" id="join-form" novalidate>
          <h2>Je participe</h2>
          <div class="error-box hidden" data-error></div>
          <div class="row">
            <div class="field"><label for="j-pseudo">Pseudo</label><input id="j-pseudo" name="pseudo" type="text" maxlength="30" required placeholder="ex : Loutre Masquée"></div>
            <div class="field"><label for="j-email">Mail</label><input id="j-email" name="email" type="email" required placeholder="toi@exemple.fr"></div>
          </div>
          <button class="btn pink big" type="submit">Rejoindre 🎁</button>
          <p class="hint" style="margin-top:12px">Pas de mot de passe : pour revenir, il suffira de redonner ce mail et ce pseudo. Déjà inscrit·e ? Remplis le formulaire pareil, ça te reconnecte.</p>
        </form>` : `<div class="card yellow"><h3>Trop tard pour s'inscrire</h3><p>Le tirage a déjà eu lieu. Tu participes déjà ? <a href="#/connexion">Connecte-toi ici</a>.</p></div>`}
      </div>
      ${memeHTML(open ? memeByEmoji('🦩') : memeByEmoji('🐌'), 'meme-side')}
    </div>`;
    const form = document.getElementById('join-form');
    if (!form) return;
    form.addEventListener('submit', async (e) => {
      e.preventDefault();
      const errBox = form.querySelector('[data-error]');
      errBox.classList.add('hidden');
      const btn = form.querySelector('button');
      try {
        const r = await withBusy(btn, () => rpc('join_event', { p_code: code, p_email: form.email.value, p_pseudo: form.pseudo.value }));
        saveLink('me', r.token, ev.name);
        toast('Bienvenue ! 🎉');
        location.hash = `#/me/${r.token}`;
      } catch (err) {
        errBox.textContent = err.message;
        errBox.classList.remove('hidden');
      }
    });
  }

  // ------------------------------------------------------------------
  //  Page : espace participant
  // ------------------------------------------------------------------
  async function renderMe(token) {
    loading();
    let d;
    try { d = await rpc('get_me', { p_token: token }); } catch (e) { forgetLink('me', token); return notFound(e.message); }
    const ev = d.event;
    saveLink('me', token, ev.name);
    const others = d.participants.filter((p) => !p.is_me);

    const targetBlock = d.target ? `<div class="reveal" id="reveal">
        <button class="cover" type="button" data-reveal>Clique pour voir ta cible<small>(vérifie que personne ne regarde par-dessus ton épaule 🦉)</small></button>
        <div class="blurred" data-hidden>
          <p style="font-weight:800;margin:0">Tu offres un cadeau à</p>
          <div class="target-name">${animalFor(d.target.pseudo)} ${esc(d.target.pseudo)}</div>
          <p>Budget : <b>${esc(budgetText(ev))}</b>${ev.event_date ? ` · le <b>${esc(dateText(ev.event_date))}</b>` : ''}</p>
          <div class="wishbox">${d.target.wishlist ? `<b>Ses idées :</b>\n${esc(d.target.wishlist)}` : `<b>Pas encore d'idées.</b> Reviens plus tard, ou improvise (avec classe).`}</div>
        </div>
      </div>` : `<div class="card yellow tilt-l"><h2>En attente du tirage ⏳</h2>
        <p>Dès que <b>${esc(ev.admin_pseudo)}</b> lance le tirage, ta cible apparaîtra ici. En attendant, écris tes idées : ton Santa mystère te remerciera.</p></div>`;

    $app.innerHTML = `${configBanner()}
    <div class="section-title"><h2>${esc(ev.name)}</h2>${statusBadge(ev)}</div>
    <p class="muted">Connecté·e en tant que <b>${animalFor(d.me.pseudo)} ${esc(d.me.pseudo)}</b> (${esc(d.me.email)})</p>
    <div class="layout">
      <div>
        ${targetBlock}
        <form class="card" id="me-form">
          <h3>Mes idées de cadeaux</h3>
          <p class="hint">Visible par tous les participants (donc par ton Santa mystère). Goûts, tailles, trucs à éviter…</p>
          <div class="field"><label for="m-pseudo">Mon pseudo <span class="hint">(c'est aussi ton identifiant avec ton mail)</span></label><input id="m-pseudo" name="pseudo" type="text" maxlength="30" value="${esc(d.me.pseudo)}"></div>
          <div class="field"><label for="m-wish">Mes idées</label><textarea id="m-wish" name="wish" maxlength="1000" placeholder="J'aime : les plantes increvables, le thé fumé, les chaussettes rigolotes.&#10;J'évite : les bougies parfumées.">${esc(d.me.wishlist)}</textarea></div>
          <button class="btn" type="submit">Enregistrer</button>
        </form>
        <div class="card">
          <h3>Les autres participants (${others.length})</h3>
          ${others.length ? `<div class="people">${others.map((p) => `<div class="person"><div class="av">${animalFor(p.pseudo)}</div><div><div class="who">${esc(p.pseudo)}</div><div class="wish">${p.wishlist ? esc(p.wishlist) : '<span class="muted">Pas encore d\'idées…</span>'}</div></div></div>`).join('')}</div>` : '<p class="muted">Personne pour l\'instant. Partage le lien !</p>'}
        </div>
      </div>
      <div>
        <div class="card lilac"><h3>L'événement</h3>${eventSummary(ev)}</div>
        ${ev.status === 'open' ? `<div class="card"><h3>Inviter quelqu'un</h3><p class="small">Envoie-lui ce lien d'inscription :</p>
          <div class="share"><input type="text" readonly value="${esc(baseUrl() + '#/join/' + ev.code)}"><button class="btn small" data-copy>Copier</button></div></div>` : ''}
        ${memeHTML(d.target ? memeByEmoji('🦉') : memeByEmoji('🦫'), 'meme-side')}
        ${ev.status === 'open' ? `<p class="center"><button class="btn small white" data-leave>Quitter l'événement</button></p>` : ''}
      </div>
    </div>`;

    const rev = $app.querySelector('[data-reveal]');
    if (rev) rev.addEventListener('click', () => { rev.remove(); $app.querySelector('[data-hidden]').classList.remove('blurred'); });
    const copy = $app.querySelector('[data-copy]');
    if (copy) copy.addEventListener('click', () => copyText(copy.previousElementSibling.value));
    const form = document.getElementById('me-form');
    form.addEventListener('submit', async (e) => {
      e.preventDefault();
      try {
        await withBusy(form.querySelector('button'), () => rpc('update_me', { p_token: token, p_pseudo: form.pseudo.value, p_wishlist: form.wish.value }));
        toast('Enregistré ! Ton Santa mystère va adorer 🦝');
        renderMe(token);
      } catch { /* toast */ }
    });
    const leave = $app.querySelector('[data-leave]');
    if (leave) leave.addEventListener('click', async () => {
      const ok = await confirmModal({ title: "Quitter l'événement ?", body: 'Tu ne seras plus dans le tirage. Tu pourras te réinscrire avec le lien tant que le tirage n\'a pas eu lieu.', okLabel: 'Je quitte', okClass: 'danger', meme: memeByEmoji('🐐') });
      if (!ok) return;
      try { await rpc('leave_event', { p_token: token }); forgetLink('me', token); toast('Tu as quitté l\'événement.'); location.hash = '#/'; }
      catch (e) { toast(e.message, true); }
    });
  }

  // ------------------------------------------------------------------
  //  Page : espace orga
  // ------------------------------------------------------------------
  async function renderAdmin(token) {
    loading();
    let ev;
    try { ev = await rpc('get_admin', { p_admin_token: token }); } catch (e) { forgetLink('admin', token); return notFound(e.message); }
    saveLink('admin', token, ev.name);
    const fresh = sessionStorage.getItem('santaleatoire:fresh') === token;
    if (fresh) sessionStorage.removeItem('santaleatoire:fresh');
    const open = ev.status === 'open';
    const n = ev.participants.length;
    const joinUrl = baseUrl() + '#/join/' + ev.code;
    const adminIsIn = ev.participants.some((p) => p.email === ev.admin_email);
    const myLink = savedLinks().find((l) => l.type === 'me' && l.name === ev.name);
    const byId = Object.fromEntries(ev.participants.map((p) => [p.id, p]));
    const exclusions = ev.exclusions || [];
    const exSet = new Set(exclusions.map((x) => x.giver_id + '>' + x.receiver_id));
    const seen = new Set();
    const exItems = [];
    for (const x of exclusions) {
      const k = x.giver_id + '>' + x.receiver_id, rev = x.receiver_id + '>' + x.giver_id;
      if (seen.has(k) || !byId[x.giver_id] || !byId[x.receiver_id]) continue;
      const both = exSet.has(rev);
      seen.add(k); if (both) seen.add(rev);
      exItems.push({ g: x.giver_id, r: x.receiver_id, both });
    }
    const who = (id) => `${animalFor(byId[id].pseudo)} ${esc(byId[id].pseudo)}`;
    const options = ev.participants.map((p) => `<option value="${esc(p.id)}">${esc(p.pseudo)}</option>`).join('');
    const exclBlock = ('exclusions' in ev) && (open || exItems.length) ? `<div class="card">
        <h3>Exclusions ${exItems.length ? `(${exItems.length})` : ''}</h3>
        <p class="hint">Pour que deux personnes ne tombent pas l'une sur l'autre : un couple, des colocs, deux frères…</p>
        ${exItems.length ? `<div class="excl-list">${exItems.map((x) => `<div class="excl">
            <span>${who(x.g)} <b class="arrow" title="${x.both ? 'dans les deux sens' : 'dans un seul sens'}">${x.both ? '⇄' : '→'}</b> ${who(x.r)}</span>
            ${open ? `<button class="btn small white" data-unex="${esc(x.g)}|${esc(x.r)}|${x.both ? 1 : 0}" title="Supprimer">✕</button>` : ''}
          </div>`).join('')}</div>` : ''}
        ${open ? (n >= 2 ? `<form id="excl-form" class="excl-form">
            <div class="row">
              <div class="field"><label for="x-g">Cette personne…</label><select id="x-g" name="g">${options}</select></div>
              <div class="field"><label for="x-r">…ne doit pas tomber sur</label><select id="x-r" name="r">${options}</select></div>
            </div>
            <div class="field"><label class="checkbox"><input type="checkbox" name="both" checked> Dans les deux sens (ni l'un ni l'autre)</label></div>
            <button class="btn yellow" type="submit">Ajouter l'exclusion 🚫</button>
          </form>` : '<p class="muted small">Il faut au moins 2 participants pour ajouter une exclusion.</p>') : ''}
      </div>` : '';

    const drawBlock = open ? `<div class="card lime">
        <h2>Le grand tirage</h2>
        <p>${n < 3 ? `Il faut au moins <b>3 participants</b> (vous êtes ${n}). Encore ${3 - n} et c'est bon.` : `<b>${n} participants</b> prêts. Une fois lancé, plus personne ne peut rejoindre et chacun découvre sa cible dans son espace.`}</p>
        <button class="btn pink big" data-draw ${n < 3 ? 'disabled' : ''}>Lancer le tirage 🎲</button>
      </div>` : `<div class="card lime"><h2>Tirage fait ✅</h2>
        <p>Le ${esc(new Date(ev.drawn_at).toLocaleString('fr-FR', { dateStyle: 'long', timeStyle: 'short' }))}, chacun des ${n} participants peut voir sa cible dans son espace.</p>
        <p><b>Et toi, tu ne sais rien.</b> C'est le principe 🙈. ${adminIsIn ? (myLink ? `Ta propre cible est dans <a href="#/me/${esc(myLink.token)}">ton espace participant</a>.` : 'Ta propre cible est dans ton espace participant (« Me connecter »).') : ''}</p></div>`;

    $app.innerHTML = `${configBanner()}
    ${fresh ? `<div class="card yellow tilt-r"><h3>🎉 C'est créé !</h3><p>Pour revenir ici depuis n'importe quel appareil : « Me connecter » avec ton mail et ton pseudo. Maintenant, invite du monde 👇</p></div>` : ''}
    <div class="section-title"><h2>${esc(ev.name)}</h2>${statusBadge(ev)}<span class="sticker">mode orga</span></div>
    <div class="layout">
      <div>
        ${open ? `<div class="card">
          <h3>Inviter des gens</h3>
          <p class="small">Le lien d'inscription, à coller dans le groupe WhatsApp / Slack / Discord :</p>
          <div class="share"><input type="text" readonly value="${esc(joinUrl)}" id="join-url"><button class="btn small" data-copy>Copier</button>${navigator.share ? '<button class="btn small white" data-share>Partager</button>' : ''}</div>
        </div>` : ''}

        ${drawBlock}

        <div class="card">
          <h3>Participants (${n})</h3>
          ${n ? `<table class="people-table"><thead><tr><th>Pseudo</th><th>Mail</th><th>Idées</th>${open ? '<th></th>' : ''}</tr></thead><tbody>
            ${ev.participants.map((p) => `<tr><td><b>${animalFor(p.pseudo)} ${esc(p.pseudo)}</b></td><td class="email">${esc(p.email)}</td><td>${p.has_wishlist ? '✅' : '—'}</td>${open ? `<td><button class="btn small white" data-remove="${esc(p.id)}" data-pseudo="${esc(p.pseudo)}" title="Retirer">✕</button></td>` : ''}</tr>`).join('')}
          </tbody></table>` : '<p class="muted">Personne encore. Le capybara attend patiemment.</p>'}
        </div>

      </div>

      <div>
        ${exclBlock}
        <form class="card lilac" id="edit-form">
          <h3>Réglages</h3>
          <div class="field"><label for="e-name">Nom</label><input id="e-name" name="name" type="text" maxlength="80" value="${esc(ev.name)}"></div>
          <div class="row">
            <div class="field"><label for="e-min">Budget min (€)</label><input id="e-min" name="bmin" type="number" min="0" value="${ev.budget_min ?? ''}"></div>
            <div class="field"><label for="e-max">Budget max (€)</label><input id="e-max" name="bmax" type="number" min="0" value="${ev.budget_max ?? ''}"></div>
          </div>
          <div class="field"><label for="e-date">Date de l'échange</label><input id="e-date" name="date" type="date" value="${esc(ev.event_date || '')}"></div>
          <div class="field"><label for="e-desc">Petit mot</label><textarea id="e-desc" name="desc" maxlength="1000">${esc(ev.description)}</textarea></div>
          <button class="btn" type="submit">Enregistrer</button>
        </form>
        ${memeHTML(open ? memeByEmoji('🦝') : memeByEmoji('🦉'), 'meme-side')}
        <div class="card"><h3>Zone dangereuse</h3><p class="small">Supprime l'événement, ses participants et le tirage. Irréversible.</p><button class="btn danger small" data-delete>Supprimer l'événement</button></div>
      </div>
    </div>`;

    const copy = $app.querySelector('[data-copy]');
    if (copy) copy.addEventListener('click', () => copyText(joinUrl));
    const share = $app.querySelector('[data-share]');
    if (share) share.addEventListener('click', () => navigator.share({ title: ev.name, text: `Rejoins le Secret Santa « ${ev.name} » !`, url: joinUrl }).catch(() => {}));

    const draw = $app.querySelector('[data-draw]');
    if (draw) draw.addEventListener('click', async () => {
      const ok = await confirmModal({ title: `Lancer le tirage pour ${n} personnes ?`, body: "Les inscriptions seront fermées et chacun verra sa cible dans son espace. On ne peut pas revenir en arrière.", okLabel: 'Go 🎲', okClass: 'pink', meme: memeByEmoji('🐓') });
      if (!ok) return;
      try {
        const r = await withBusy(draw, () => rpc('start_draw', { p_admin_token: token }));
        await confirmModal({ title: 'Tirage terminé 🎉', body: `${r.count} cibles tirées. Chacun peut aller voir la sienne, et toi tu ne sais rien. Parfait.`, okLabel: 'Trop bien', meme: memeByEmoji('🦦') });
        renderAdmin(token);
      } catch { /* toast */ }
    });

    const exf = document.getElementById('excl-form');
    if (exf) {
      if (ev.participants.length > 1) exf.r.selectedIndex = 1;
      exf.addEventListener('submit', async (e) => {
        e.preventDefault();
        if (exf.g.value === exf.r.value) return toast('Choisis deux personnes différentes 🦆', true);
        try {
          await withBusy(exf.querySelector('button'), () => rpc('add_exclusion', { p_admin_token: token, p_giver: exf.g.value, p_receiver: exf.r.value, p_both: exf.both.checked }));
          toast('Exclusion ajoutée 🚫');
          renderAdmin(token);
        } catch { /* toast */ }
      });
    }
    $app.querySelectorAll('[data-unex]').forEach((b) => b.addEventListener('click', async () => {
      const [g, r, both] = b.dataset.unex.split('|');
      try { await rpc('remove_exclusion', { p_admin_token: token, p_giver: g, p_receiver: r, p_both: both === '1' }); toast('Exclusion retirée.'); renderAdmin(token); }
      catch (e) { toast(e.message, true); }
    }));

    $app.querySelectorAll('[data-remove]').forEach((b) => b.addEventListener('click', async () => {
      const ok = await confirmModal({ title: `Retirer ${esc(b.dataset.pseudo)} ?`, body: "Cette personne ne fera plus partie du tirage (elle pourra se réinscrire avec le lien).", okLabel: 'Retirer', okClass: 'danger' });
      if (!ok) return;
      try { await rpc('remove_participant', { p_admin_token: token, p_participant_id: b.dataset.remove }); toast('Retiré·e.'); renderAdmin(token); }
      catch (e) { toast(e.message, true); }
    }));

    const edit = document.getElementById('edit-form');
    edit.addEventListener('submit', async (e) => {
      e.preventDefault();
      try {
        await withBusy(edit.querySelector('button'), () => rpc('update_event', {
          p_admin_token: token, p_name: edit.name.value, p_description: edit.desc.value,
          p_budget_min: numOrNull(edit.bmin.value), p_budget_max: numOrNull(edit.bmax.value), p_event_date: edit.date.value || null,
        }));
        toast('Réglages enregistrés ✅');
        renderAdmin(token);
      } catch { /* toast */ }
    });

    $app.querySelector('[data-delete]').addEventListener('click', async () => {
      const ok = await confirmModal({ title: 'Supprimer pour de vrai ?', body: `« ${esc(ev.name)} », ses ${n} participants et le tirage disparaîtront. Les liens ne marcheront plus.`, okLabel: 'Supprimer', okClass: 'danger', meme: memeByEmoji('🐊') });
      if (!ok) return;
      try { await rpc('delete_event', { p_admin_token: token }); forgetLink('admin', token); toast('Événement supprimé.'); location.hash = '#/'; }
      catch (e) { toast(e.message, true); }
    });
  }

  async function copyText(text) {
    try { await navigator.clipboard.writeText(text); toast('Lien copié 📋'); }
    catch {
      const i = document.createElement('input'); i.value = text; document.body.appendChild(i); i.select();
      try { document.execCommand('copy'); toast('Lien copié 📋'); } catch { toast('Copie impossible, sélectionne le lien à la main', true); }
      i.remove();
    }
  }

  // ------------------------------------------------------------------
  //  Routeur
  // ------------------------------------------------------------------
  function route() {
    const [, page, arg] = (location.hash.replace(/^#/, '') || '/').split('/');
    window.scrollTo(0, 0);
    const safe = (p) => Promise.resolve(p).catch((e) => { console.error(e); notFound('Le raton laveur a trébuché : ' + e.message); });
    if (page === 'join' && arg) return safe(renderJoin(decodeURIComponent(arg)));
    if (page === 'me' && arg) return safe(renderMe(decodeURIComponent(arg)));
    if (page === 'admin' && arg) return safe(renderAdmin(decodeURIComponent(arg)));
    if (page === 'connexion' || page === 'retrouver') return renderLogin();
    if (location.hash === '#create') return; // ancre interne
    return renderHome();
  }
  window.addEventListener('hashchange', route);
  route();
})();
