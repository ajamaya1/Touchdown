// A small pretend page for the tests, pasted in front of td.js. Only what the header and the Metrics page use. Nothing is drawn.
class Node {
  constructor(tag) { this.tag = tag; this.kids = []; this.at = {}; this.className = ''; this.dataset = {}; this.hidden = false; this.style = { setProperty() { } }; this.value = ''; }
  get classList() { const l = () => this.className.split(' ').filter(Boolean), set = x => { this.className = x.join(' '); }; return { contains: c => l().includes(c), add: c => { if (!l().includes(c)) set([...l(), c]); }, remove: c => set(l().filter(x => x !== c)), toggle: (c, on = !l().includes(c)) => { set(l().filter(x => x !== c)); if (on) set([...l(), c]); } }; }
  put(k) { return k.map(x => { if (x instanceof Node) x.parent = this; return x; }); }
  append(...k) { this.kids.push(...this.put(k)); } prepend(...k) { this.kids.unshift(...this.put(k)); } appendChild(k) { this.append(k); return k; }
  replaceChildren(...k) { this.kids = []; this.append(...k); }
  replaceWith(...k) { const l = this.parent.kids; l.splice(l.indexOf(this), 1, ...this.parent.put(k)); } remove() { if (this.parent) this.parent.kids = this.parent.kids.filter(x => x !== this); }
  setAttribute(k, v) { if (k === 'class') this.className = v; else if (k === 'hidden') this.hidden = true; else if (k === 'id') this.id = v; else { this.at[k] = v; if (k === 'value') this.value = v; } } removeAttribute(k) { delete this.at[k]; } getAttribute(k) { return this.at[k] ?? null; }
  get children() { return this.kids.filter(k => k instanceof Node); } get lastChild() { return this.kids.at(-1); } get firstChild() { return this.kids[0]; } get options() { return this.children; } get selectedOptions() { return [this.all().find(o => o.tag === 'option' && o.value === this.value) || new Node('option')]; }
  get textContent() { return this.kids.map(k => k.textContent ?? k).join(''); } set textContent(t) { this.kids = [String(t)]; }
  all() { return this.children.flatMap(k => [k, ...k.all()]); }
  querySelector(q) { const [tag, c] = q.split('.'); return this.all().find(k => k.tag === tag && (!c || k.classList.contains(c))) || null; } querySelectorAll() { return []; } addEventListener() { } focus() { }
}
globalThis.Node = Node; const body = new Node('body'), byId = {};
globalThis.document = { body, hidden: false, title: '', documentElement: new Node('html'), createElement: t => new Node(t), createElementNS: (n, t) => new Node(t), querySelector: q => body.querySelector(q), querySelectorAll: () => [], getElementById: id => byId[id] ||= new Node('div'), addEventListener() { } };
const shelf = new Map(), storage = () => ({ getItem: k => shelf.get(k) ?? null, setItem: (k, v) => shelf.set(k, String(v)), removeItem: k => shelf.delete(k) });
const keepIn = s => Object.defineProperty(globalThis, 'sessionStorage', { configurable: true, get: s }); keepIn(storage); Object.defineProperty(globalThis, 'localStorage', { configurable: true, get: () => { throw new Error('off'); } });
globalThis.location = { href: 'https://live.contoso.example/metrics', search: '', hash: '', reload() { } };
const reply = (status, data) => ({ status, ok: status < 300, type: 'basic', json: async () => data }), soon = (ms = 0) => new Promise(r => setTimeout(r, ms));
