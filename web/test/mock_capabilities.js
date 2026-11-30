(() => {
  const peerId = Math.random().toString(36).slice(2, 10);
  const load = () => JSON.parse(localStorage.getItem('mockdb') || '{}');
  const listeners = new Set();
  const notify = () => listeners.forEach(f => f());
  window.addEventListener('storage', e => { if (e.key === 'mockdb') notify(); });
  const write = fn => { const d = load(); fn(d); localStorage.setItem('mockdb', JSON.stringify(d)); setTimeout(notify, 5); };
  const snapDoc = (path, d) => ({ id: path.split('/').pop(), exists: d !== undefined, data: () => d, metadata: { fromCache: false, hasPendingWrites: false } });
  function docRef(path) {
    return {
      id: path.split('/').pop(), path,
      get: async () => snapDoc(path, load()[path]),
      set: async data => write(d => { d[path] = JSON.parse(JSON.stringify(data)); }),
      update: async data => write(d => { if (!d[path]) throw { code: 'invalid_argument' }; Object.assign(d[path], data); }),
      delete: async () => write(d => { delete d[path]; }),
      onSnapshot(next) { let prev; const f = () => { const v = JSON.stringify(load()[path]); if (v !== prev) { prev = v; next(snapDoc(path, load()[path])); } }; listeners.add(f); setTimeout(f, 5); return () => listeners.delete(f); },
      collection: p => colRef(path + '/' + p),
    };
  }
  function colRef(path, ord, lim) {
    const depth = path.split('/').length + 1;
    const list = () => {
      const d = load();
      let docs = Object.keys(d).filter(k => k.startsWith(path + '/') && k.split('/').length === depth).map(k => [k, d[k]]);
      if (ord) docs.sort((a, b) => (a[1][ord[0]] - b[1][ord[0]]) * (ord[1] === 'desc' ? -1 : 1)); else docs.sort();
      if (lim) docs = docs.slice(0, lim);
      return docs;
    };
    return {
      path,
      doc: id => docRef(path + '/' + (id || Math.random().toString(36).slice(2))),
      add: async data => { const r = docRef(path + '/' + Math.random().toString(36).slice(2)); await r.set(data); return r; },
      orderBy: (f, dir) => colRef(path, [f, dir || 'asc'], lim),
      limit: n => colRef(path, ord, n),
      onSnapshot(next) {
        let prev = new Map();
        const f = () => {
          const docs = list(), cur = new Map(docs.map(([k, v]) => [k, JSON.stringify(v)]));
          const ch = [];
          for (const [k, v] of docs) if (!prev.has(k)) ch.push({ type: 'added', doc: snapDoc(k, v) }); else if (prev.get(k) !== cur.get(k)) ch.push({ type: 'modified', doc: snapDoc(k, v) });
          for (const k of prev.keys()) if (!cur.has(k)) ch.push({ type: 'removed', doc: snapDoc(k, JSON.parse(prev.get(k))) });
          prev = cur;
          if (ch.length || f.first) { f.first = false; const snaps = docs.map(([k, v]) => snapDoc(k, v)); next({ docs: snaps, size: snaps.length, empty: !snaps.length, docChanges: () => ch, metadata: {} }); }
        };
        f.first = true; listeners.add(f); setTimeout(f, 5); return () => listeners.delete(f);
      },
    };
  }
  const DB = { doc: docRef, collection: p => colRef(p) };

  const bc = new BroadcastChannel('mockroom');
  function joinRoom(name) {
    const topics = {}, peerFns = new Set(), conn = new Set();
    const peers = new Map();
    let mine = {};
    const mk = (id, pres) => Object.freeze({ peer: id, by: null, isMe: id === peerId, sameTab: id === peerId, kind: 'viewer', guest: false, presence: pres, updatedAt: Date.now() });
    const fire = (joined, left, updated) => { const arr = [...peers.values()]; peerFns.forEach(f => f({ peers: arr, joined, left, updated })); };
    peers.set(peerId, mk(peerId, mine));
    bc.onmessage = e => {
      const m = e.data; if (m.room !== name) return;
      if (m.t === 'emit') (topics[m.topic] || []).forEach(f => f({ peer: m.peer, by: null, isMe: false, sameTab: false, kind: 'viewer', guest: false, topic: m.topic, data: m.data }));
      if (m.t === 'pres') { const had = peers.has(m.peer); const p = mk(m.peer, m.pres); peers.set(m.peer, p); fire(had ? [] : [p], [], had ? [p] : []); if (m.hello) bc.postMessage({ t: 'pres', room: name, peer: peerId, pres: mine }); }
      if (m.t === 'leave') { const p = peers.get(m.peer); if (p) { peers.delete(m.peer); fire([], [p], []); } }
    };
    window.addEventListener('beforeunload', () => bc.postMessage({ t: 'leave', room: name, peer: peerId }));
    return {
      name,
      emit: async (topic, data) => { bc.postMessage({ t: 'emit', room: name, peer: peerId, topic, data }); (topics[topic] || []).forEach(f => f({ peer: peerId, isMe: true, sameTab: true, topic, data })); },
      on: (topic, fn) => { (topics[topic] = topics[topic] || []).push(fn); return () => {}; },
      presence: async patch => { mine = { ...mine, ...patch }; for (const k in mine) if (mine[k] === null) delete mine[k]; const p = mk(peerId, mine); peers.set(peerId, p); fire([], [], [p]); bc.postMessage({ t: 'pres', room: name, peer: peerId, pres: mine, hello: !mine._h }); mine._h = 1; },
      peers: () => [...peers.values()],
      onPeers: fn => { peerFns.add(fn); setTimeout(() => fn({ peers: [...peers.values()], joined: [...peers.values()], left: [], updated: [] }), 1); return () => peerFns.delete(fn); },
      onConnection: fn => { setTimeout(() => fn(true), 1); return () => {}; },
      connected: () => true,
      leave: async () => bc.postMessage({ t: 'leave', room: name, peer: peerId }),
    };
  }
  const ROOM = { join: async n => joinRoom(n) };
  window.claude = { use: async n => n === 'db' ? DB : n === 'room' ? ROOM : null };
})();
