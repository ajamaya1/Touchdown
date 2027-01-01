# The shared parts of every page

`td.css` and `td.js` are the one source for how Live, Metrics, Configurator and digital signage look and behave. The server pastes both into a page when it sends it, so a page stays one file and loads nothing else.

To try the pages with made-up data: `node Dev/Start-DevBuilder.mjs`, then open `/cases`. Every part at once is on `/parts` (and `/parts?wall`). Pictures: `node Dev/design/shoot.mjs <folder> <address>`. The code of that page, `Dev/design/parts.html`, is the longer example for everything below.

## A page

```html
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Live - Touchdown</title>
<style>/*td-shared-css*/
/* only what this page alone needs, with the tokens below */
</style>
</head>
<body>
<main class="page" id="page"></main>
<script>/*td-shared-js*/
td.header('live').then(me => { /* me.name, me.role: 'admin', 'viewer' or '' */ });
</script>
</body>
</html>
```

Rules, checked by `Tests/Design.Tests.ps1`:

- Each mark exactly once. No `<link>`, no `<script src>`, no web address.
- No colors of its own: no `#rrggbb`, no `--bg:` and so on. Use `var(--accent)`. Only the Configurator may have some, for the window and the alert examples it draws: put them between the comments `/* <own-colors> */` and `/* </own-colors> */`.
- Do not use `innerHTML`. Every helper puts text on the page as text.
- Do not name a variable `td`.

## Tokens

- Surfaces: `main.page` has the page color (`--bg`). On it lie rounded surfaces (`--card`): counters (`.count`), lists (`.wrapx`), panels (`.panel`) and "nothing to show" (`.empty`). Never one inside another: a list in a panel has no border or background of its own. Inside a surface, thin lines divide. Nothing is see-through, and there are no shadows, lights or blur, so a slow computer can draw it. `--hover` and `--chosen` are for a row or a tab, `--ctl` is for buttons and fields.
- Surfaces that cover something, such as a message box: `--card`. Also `--bg` page, `--raise` tags, `--track` empty part of a bar.
- Lines: `--line` dividers, `--edge` button borders, `--field` input borders.
- Text: `--ink`, `--soft` second line, `--faint` times and footers.
- Colors: `--accent`, `--on-accent` (text on it), `--ok`, `--warn`, `--bad`, `--info` (notes), `--idle`. Each has a light background: `--accent-wash`, `--ok-wash` and so on. `--warn-bar` is the yellow for bars and dots, which need less contrast than text.
- Space: `--s1` 4, `--s2` 8, `--s3` 12, `--s4` 16, `--s5` 24, `--s6` 32, `--s7` 48.
- Corners: `--r-ctl` 10, `--r-card` 14, `--r-sheet` 24, `--r-pill`. Text: `--t-xs` 12, `--t-sm` 13, `--t-md` 14, `--t-lg` 16, `--t-xl` 20, `--t-2xl` 28.
- Dark and light follow the computer. `<html data-theme="dark">` or `"light"` fixes one.

A **kind** is one of `go`, `ok`, `warn`, `bad`, `info`, `idle`. As a class it is `s-go`, `s-ok` and so on, and sets the color `--c` and the light background `--w`.

**Each color has one meaning, on all pages:**

| Kind | Color | Means |
|---|---|---|
| `ok` | Green | Done |
| `go` | Blue | Running now. Charts that only count are blue too |
| `warn` | Yellow | Might be an issue, or waits for somebody: late, trying again, needs a restart, no contact, waits for a policy answer, declined |
| `bad` | Red | Failed |
| `idle` | Grey | Not started yet, paused or closed |

Take the color of a setup from `td.kindOfRun`, never from your own list. When it is not clear how something went, give no kind. A color never stands alone: the words say it too.

## Functions

### Building

| Function | What it does | Example |
|---|---|---|
| `td.el(tag, class, ...parts)` | Makes an element. Parts are text, elements or lists; empty ones are left out | `td.el('p', 'soft', 'Hello')` |
| `td.el(tag, {...}, ...parts)` | The same with attributes. `on...` takes a function. `null` and `false` are left out, so write `'aria-expanded': String(open)` | `td.el('a', { class: 'btn', href: 'live' }, 'Live')` |
| `td.icon(name, 'lg')` | An icon, always beside a word. Names: laptop desktop go ok warn bad late pause quiet no swap search down chev up rise fall cards list info bell plus mark | `td.icon('down')` |

### Motion

Only two things move: a row that opens or closes, and the length of a bar. Nothing moves because new data came in. Each of these does nothing for somebody who asked their computer for less motion. Do not write another way around that.

| Function | What it does | Example |
|---|---|---|
| `td.arrive(element, x, y, ms)` | Something new comes in from a few pixels away. Only digital signage uses it | `td.arrive(panel, 10, 0)` |
| `td.tick(element)` | A number or a word that changed. Only digital signage uses it | `td.tick(b)` |
| `td.unfold(element, from)`, `td.fold(element, done)` | Opens or closes to its height. `fold` calls `done` after it, and gives `false` when nothing may move: then take the element away yourself | `if (!td.fold(box, f)) f()` |
| `td.move(element, frames, ms, more)` | Any other movement. Use only `transform` and `opacity` | `td.move(row, [{ opacity: 0 }, { opacity: 1 }])` |
| `td.still()` | True when nothing may move | `if (td.still()) return` |

### Status words

| Function | What it does | Example |
|---|---|---|
| `td.STATUS` | For each status: `word`, `icon`, `kind`, `tab` (now, help, done). Keys: progress ready paused late quiet declined failed finished replaced | `td.STATUS.late.word` |
| `td.STAGES`, `td.TABS` | The stage names in order; the names of the four tabs | `td.TABS.help` |
| `td.statusOf(run)` | The key for a setup from `/live/data`. Reads `status`, else `state`, and knows a declined policy. `''` from a relay that sends neither | `td.statusOf(r)` |
| `td.tabOf(run)` | The counter and tab a setup is under: `now`, `prep`, `help`, `done`, or `old` when it was replaced. Finished with problems is `help` | `td.tabOf(r)` |
| `td.kindOfRun(run)` | The kind for a setup, for its pill, bar, stage and left line. In progress is `go`, also while it waits for the policy or its window is closed. Finished with problems is `warn` | `td.kindOfRun(r)` |
| `td.fiveOf(run)`, `td.state(run, reason)` | One of the five words for a setup: In progress, Pre-provisioned, Finished, Needs attention, Failed. `td.state` draws it as a dot, the word and the reason | `td.state(r, 'Stopped at Apps')` |
| `td.pill(status, word)` | The pill. For a setup in progress give the stage as the word ("Apps", "Policy"). `ready` is a pre-provisioned computer: everything is there and nobody signed in yet | `td.pill('progress', r.stage)` |
| `td.work(what, percent)`, `td.workWord(what, percent)` | One app or script, with icon or only the words: waiting downloading installing installed already skipped late failed done | `td.work('downloading', 40)` |
| `td.mark(kind, text, icon)` | Icon and words in the color of the kind | `td.mark('bad', 'Failed, code 1603')` |
| `td.WORK` | The word, icon and kind for each of those | `td.WORK.failed.icon` |
| `td.tag(text, kind)`, `td.dot(kind)` | A small gray tag; a dot, which is never the only sign | `td.tag('You')` |

### Bars, lists and tables

| Function | What it does | Example |
|---|---|---|
| `td.bar(value, max, { kind, name, text })` | A bar. `name` and `text` are read out loud | `td.bar(62, 100, { name: 'Setup', text: '62%' })` |
| `td.meter(name, text, value, max, { kind, wide, title })` | Name left, value right, bar under it. Put them in `<div class="meters">` | `td.meter('Apps', '5 of 8', 5, 8)` |
| `td.numberBar(value, max, text, kind)` | A bar with its number, for a cell with class `w` | `td.numberBar(14, 40, 14)` |
| `td.steps([{ name, text, state, kind }], { value, text })` | The stages under a bar with one part for each, or as a list on a phone. `state`: done (green), on (blue), stop (red) or nothing (grey). `kind` is another color for the one that is on, and `none` is no color. `value`: how far the whole bar is, in percent | `td.steps([{ name: 'Apps', text: '5 of 8', state: 'on' }], { value: 62 })` |
| `td.doing([{ name, text, kind, icon, why }], label, more)` | What is happening now, or what went wrong. `more` is a button under it | `td.doing([{ name: 'OneDrive', text: 'Waiting' }])` |
| `td.kv([[name, value]])` | Facts in columns. Empty ones are left out | `td.kv([['Memory', '16 GB']])` |
| `td.table(heads, rows, { stack, label })` | A small table. A head is `'Name'` or `['Time', 'r']` (r right, w wide). On a phone each row becomes two lines, unless `stack: false` | `td.table(['App', ['Time', 'r']], [['Teams', '2 min']])` |
| `td.logPart(name, right)`, `td.logLine({ time, about, text, kind, source, note })` | Lines for `<ul class="log" tabindex="0">`. `kind` ok, warn or bad colors the whole line and is read out as done, warning or failed. No kind is an ordinary line | `td.logLine({ time: e.timeUtc, about: 'App', text: e.detail })` |
| `td.days([{ label, n, off }], one, many)` | A bar for each day, with a scale, words on hover and focus, and arrow keys | `td.days([{ label: 'Dec 18', n: 23 }])` |
| `td.tip(element, text)` | Shows words above an element on hover and focus | `td.tip(e, 'Dec 18: 23')` |

### Controls

| Function | What it does | Example |
|---|---|---|
| `td.button(text, onclick, { kind, icon, label, ... })` | `kind`: main (one on a page), text, danger, or `'text danger'` | `td.button('Edit', f, { kind: 'text' })` |
| `td.busy(button, text)` | Says what it is doing and ignores clicks. `td.busy(button)` puts it back | `td.busy(b, 'Saving')` |
| `td.tabs(list, picked, pick, { label, panel })` | Counters that are tabs, with arrow keys: `{ id, name, value, small, icon, kind }`. Keep the element and call `.show(list, picked)` with new numbers | `row.show(counts, tab)` |
| `td.counter({ name, value, small, icon, kind, more, trend })` | One counter as a plain box. No value shows a dash. `trend`: rise or fall | `td.counter({ name: 'Finished', value: 31 })` |
| `td.seg(label, [[id, name, icon]], picked, pick)` | A few choices side by side. `.show(id)` marks another | `td.seg('View', [['cards', 'Cards']], 'cards', f)` |
| `td.select(label, [[value, name]], picked, pick, more)` | A drop-down. `.fill(list)` puts in new choices | `td.select('Site', list, '', f)` |
| `td.search(label, type)` | The search field. `type(text)` on every key | `td.search('Find a computer', f)` |
| `td.field(name, input, help)` | Label, field, help. `.wrong(text)` shows what is not right, `.wrong()` clears it | `td.field('Company name', td.el('input'))` |
| `td.toggle(name, on, change, help)`, `td.check(name, on, change, help)` | A switch at the right of its line; a check box | `td.toggle('Logo', true, f)` |
| `td.arrows(row, choose, selector)` | Arrow keys, Home and End for a row of your own | `td.arrows(row, e => pick(e))` |

### Panels, notes and questions

| Function | What it does | Example |
|---|---|---|
| `td.panel(title, text, ...parts)` | A card with a heading, for the Configurator and Metrics | `td.panel('Sites', '', table)` |
| `td.line(name, small, ...right)` | One line of a list. `small` is a text or a list of them | `td.line('IT alerts', 'Teams', button)` |
| `td.side([[id, name, count], null], picked)` | The sections at the left. `null` is a thin line. The links go to `#id` | `td.side([['look', 'Look']], 'look')` |
| `td.note(kind, title, text, ...parts)` | A note. bad is read out loud at once | `td.note('warn', '2 alerts could not be sent')` |
| `td.empty(icon, title, text, ...parts)` | Nothing to show | `td.empty('ok', 'Nothing needs attention', '...')` |
| `td.loading('cards' or 'rows', n)` | Gray outlines for the first load. `rows` are as high as the rows on Live. Live itself only says Loading | `page.replaceChildren(td.loading())` |
| `td.toast(text)` | A short line at the bottom, 6 seconds | `td.toast('Saved')` |
| `await td.confirm(title, text, yes, { no, danger })` | A question. true for yes. Focus and Escape are on no | `if (await td.confirm('Remove IT alerts?', '...', 'Remove'))` |
| `await td.dialog({ title, body, actions, big })` | Any other box. Actions are `[text, value, kind]`; the first one is what Escape does | `td.dialog({ title: 'Changes', body: list })` |

### The server, times and files

| Function | What it does | Example |
|---|---|---|
| `await td.header(current, began)` | The header and the title. current: live, metrics or settings. Shows the Configurator to admins only. The last known role of this tab is used until `api/me` answers, so nothing moves. Gives back `{ name, role }` | `const me = await td.header('live')` |
| `await td.ask(url, { body, seconds, post, began })` | An answer as data. `began` is a request for the same address that is on its way already. With `body` it is a POST with the headers the server asks for. A problem is thrown as `td.Problem` with `kind` (offline signedout denied missing conflict refused limit down), `status`, `title`, `text`, `data` | `const d = await td.ask('live')` |
| `const calm = td.patience()`, `calm.look(problem, began, had)`, `calm.ok()`, `td.getting()` | For 90 seconds "the list is still being made" is a wait and not an error. `look` gives the problem to show: one with the kind `waiting`, or the same one. `ok` after every good answer. `getting` is that wait itself | `p = calm.look(p, began, !!data)` |
| `td.trouble(problem, retry)` | The note for a problem, with the right button. Without `retry` it says "Trying again." | `catch (p) { box.replaceChildren(td.trouble(p, load)) }` |
| `td.setClock(serverUtc)`, `td.now()` | Follow the clock of the relay | `td.setClock(d.serverUtc)` |
| `td.when(t)`, `td.clock(t, seconds)`, `td.stamp(t)` | `Dec 27, 9:18 AM` (only the time when it is today); `9:18 AM`; `2026-12-27 09:18` for files | `td.when(r.startedAt)` |
| `td.time(t, 'when' or 'clock' or 'log')` | The same as an element, with the full date behind it | `td.time(e.timeUtc, 'log')` |
| `td.span(ms)`, `td.took(ms)` | `1 h 5 min`; with seconds `2 min 10 s` | `td.span(td.now() - began)` |
| `td.plural(n, one, many)` | `1 setup`, `2 setups` | `td.plural(n, 'alert')` |
| `td.keep(name, value, days)` | Remembers a choice in this browser; without a value it reads it, null when there is none | `td.keep('days', '7')` |
| `td.save(name, text, type)`, `td.csv(rows)`, `await td.copy(text)` | A file to download; rows for Excel, safe from formulas; the clipboard | `td.save('list.csv', td.csv(rows), 'text/csv')` |

## Classes without a function

- Page: `page`, `head` (title left, controls right), `tools` with `pickers`, `foot`, `stale` (old data after an error), `soft`, `faint`, `small`, `num`, `sr` (only read out loud).
- Counters: `counts` around tabs and one box; `counts even` for four equal boxes.
- Card (parts page only; Live lists computers as rows that open): `<ul class="cards">`, `<li class="pc">`, `pc open` for the full width. Inside: `pc-head` with icon, a div with `pc-name` and `pc-sub`, and the pill. A button inside `pc-name` makes the whole head clickable. Then `meters`, `facts` (one `span` each, the last with class `end`), and `detail` for two columns, `sec` for a heading with buttons.
- List: `<div class="wrapx"><table class="rows">`. Cells: `state` (pill), `name`, `grow` (bar), `go` (chevron button), `hide` for what a phone leaves out. An open row is followed by `<tr class="inside"><td colspan="...">`. To leave out a column on a wider screen, do not make its cells. Hiding them with CSS breaks the `colspan`.
- Forms: `swatch` with `aria-pressed`, `hold` and `hold dk` (a picture on white or dark), `acts` (buttons at the right). The Configurator has its own layout in its own file. `set` (sections and content), `cols` (form and preview), `form`, `preview` and `line` are for the parts page only.
- Metrics: `duo` (two columns of panels, `wide` for both).
- Links that look like buttons: `btn`, `btn main`, `btn text`, `btn danger`. A link-like button: `more`.

## Digital signage

The tab opens `/wall-tvs` for an admin and the board `/wall` for a viewer.

`sign.js` and `sign.css` draw what a display shows. A page that needs them has the marks `/*td-sign-css*/` and `/*td-sign-js*/` after the shared ones, each once. `sign.read(answer, tv)` takes an answer of `/wall-data` or `/tv-data` and gives back only the allowed fields, or `null`. `sign.draw(box, data, which, at)` draws one screen into a box that is on the page already, and gives the number of pages its lists have. `sign.noPeople(data)` takes all names of people out. `sign.WIDGETS` and `sign.LAYOUTS` are what it knows. Anything else becomes the four counters. All sizes are in rem.

`<html class="wall">` makes every part larger and lets sizes follow the width of the screen. No `td.header` there. Its own classes: `w-top` with `mark` and `w-clock`, `w-stages` (rows of name, `td.bar`, `b`), `w-sites` with `w-site` (an `h3` and a `dl`), `w-pages` (dots, `on` for this one), `w-full` (one message in the middle).
