# The page where an admin changes Touchdown. Run with PowerShell 7. The page's own rules run in Node, and what they make is checked with the code computers use.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Client\Touchdown.Checks.ps1"; . "$root\Client\Touchdown.Config.ps1"
Set-StrictMode -Off
$node = (Get-Command node -ErrorAction SilentlyContinue).Source
$page = [IO.File]::ReadAllText("$root\LiveView\Builder\index.html"); $board = [IO.File]::ReadAllText("$root\LiveView\Page\index.html"); $server = [IO.File]::ReadAllText("$root\Dev\Start-DevBuilder.mjs")
$rules = [regex]::Match($page, '(?s)// <rules>.*?// </rules>').Value
$builtIn = [IO.File]::ReadAllText("$root\touchdown.json")

# The names in the plan.
$wordNames = 'youTitle youDoneTitle appsTitle appsDoneTitle backgroundTitle lastStepTitle lastStepText installed running done backedUp syncing inProgress optional waiting notInstalled notDone accept decline goBack declineYes declineSignOut finishLater close closeStuck ticket copy declineTitle declineText reasonAsk reasonOptional' -split ' '
$schema = [IO.File]::ReadAllText("$root\touchdown.schema.json") | ConvertFrom-Json

# A checklist that uses every setting there is, and one that also has settings this page has never heard of.
$full = $builtIn | ConvertFrom-Json
$full.brand | Add-Member stuckTitle 'Some apps are late' -Force; $full.brand | Add-Member stuckText 'We keep trying.' -Force; $full.brand | Add-Member theme 'dark' -Force
foreach ($p in 'logo', 'logoDark', 'icon') { $full.brand | Add-Member $p 'data:image/png;base64,iVBORw0KGgo=' -Force }
$full.brand.ticketUrl = 'https://help.contoso.example'; $full.accept.linkUrl = 'https://intranet.contoso.example/policy'; $full.relayUrl = 'https://relay.contoso.example'
$full | Add-Member words ([pscustomobject]@{ youTitle = 'Your turn'; accept = 'I agree' }) -Force
$full | Add-Member messages ([pscustomobject]@{ failed = [pscustomobject]@{ title = '{user} needs help'; body = "{device}: {error}" } }) -Force
$full | Add-Member startTasks @('Contoso Printers') -Force; $full | Add-Member intuneNames ([pscustomobject]@{ '00000000-0000-4000-8000-000000000077' = 'Printer script' }) -Force
$more = @'
[ { "id": "all", "name": "Contoso VPN", "help": "Help", "required": true, "latch": true, "timeoutMinutes": 9, "slowAfterMinutes": 3, "slowNote": "Slow", "when": "desktop", "autoOpen": "Contoso.Vpn",
    "check": { "type": "app", "name": "Contoso VPN*", "minVersion": "1.2" }, "fix": { "label": "Open", "open": ["C:\\Contoso\\vpn.exe", "https://vpn.contoso.example"], "arguments": "/now" } },
  { "id": "code", "name": "Code", "required": false, "check": { "type": "msi", "code": "{00000000-0000-4000-8000-000000000001}", "minVersion": "2" } },
  { "id": "file", "name": "File", "required": false, "check": { "type": "file", "path": "C:\\Contoso\\a.dll", "minVersion": "3.0" } },
  { "id": "reg", "name": "Registry", "required": false, "check": { "type": "registry", "path": "HKLM:\\SOFTWARE\\Contoso", "name": "Ready", "equals": "1" } },
  { "id": "script", "name": "Script", "required": false, "check": { "type": "script", "file": "Test-Contoso.ps1" } },
  { "id": "web", "name": "Training", "required": false, "check": { "type": "process", "name": "Training" }, "fix": { "label": "Open", "open": ["https://training.contoso.example"] } } ]
'@ | ConvertFrom-Json
$full.items = @($full.items) + @($more)
$fullText = $full | ConvertTo-Json -Depth 20
$future = $fullText | ConvertFrom-Json
$future | Add-Member later ([pscustomobject]@{ a = @(1, [pscustomobject]@{ b = $null }) }); $future.brand | Add-Member font 'Big'; $future.timing | Add-Member nap 3; $future.accept | Add-Member twice $true
$future.items[0] | Add-Member color 'red'; $future.items[0].check | Add-Member deep @('x'); $future.items[0].fix | Add-Member how 'fast'
$futureText = $future | ConvertTo-Json -Depth 20

function Invoke-Rule {
    <# Runs the page's rules on a checklist. The code says what to give back. #>
    param([string]$Code, [string]$Checklist = $fullText)
    $js = "$rules`nconst text = $($Checklist | ConvertTo-Json -Compress); const live = JSON.parse(text), S = copy(live);`n" +
        "const out = (() => { $Code })();`nconsole.log(JSON.stringify(out).replace(/[^\x20-\x7e]/g, c => '\\u' + c.charCodeAt(0).toString(16).padStart(4, '0')));"
    $said = @($js | & $node - 2>&1); if ($LASTEXITCODE) { throw "$said" }
    $said -join "`n"
}
function Test-Made {
    <# The same check a computer does before it uses an online checklist. #>
    param([string]$Text, [string]$From = $fullText)
    $r = ConvertFrom-TdChecklist -Text $Text -BuiltIn ($From | ConvertFrom-Json) -Root "$TestDrive"
    Assert-Equal ($r.Problems -join ' | ') ''
}
function New-Root { New-Item "$TestDrive\Checks" -ItemType Directory -Force | Out-Null; Set-Content "$TestDrive\Checks\Test-Contoso.ps1" '$true'; Copy-Item "$root\Client\touchdown.schema.json" "$TestDrive" }

Describe 'Builder page: what it does not show stays as it was' {
    New-Root
    It 'gives back the shipped checklist, a full one and one from the future exactly, when nothing was changed' -Skip:(-not $node) {
        foreach ($c in $builtIn, $fullText, $futureText) {
            Assert-Equal (Invoke-Rule 'return [JSON.stringify(S) === JSON.stringify(JSON.parse(text)), changes(S, live).length, JSON.stringify(merge(live, S, live)) === JSON.stringify(live), JSON.stringify(older(live, live)) === JSON.stringify(live)]' $c) '[true,0,true,true]'
        }
    }
    It 'keeps every other setting when all the shown ones are changed' -Skip:(-not $node) {
        foreach ($c in $builtIn, $fullText, $futureText) {
            $code = @'
const flat = (v, at = '') => v && typeof v === 'object' && Object.keys(v).length ? Object.entries(v).flatMap(([k, x]) => flat(x, at + '/' + k)) : [at + '=' + JSON.stringify(v)];
const shown = [...Object.keys(MAX).filter(k => !k.startsWith('items.')), ...Object.keys(RANGE).filter(k => !k.startsWith('items.')), ...Object.keys(OURS).map(k => 'words.' + k), 'accept.text', 'brand.accent', 'brand.theme'];
for (const p of shown) put(S, live, p, p in RANGE ? RANGE[p][1] : p === 'brand.accent' ? '#112233' : p === 'brand.theme' ? 'light' : 'New');
S.items.forEach((i, n) => { for (const k of ['name', 'help', 'slowNote']) put(S, live, `items.${n}.${k}`, 'New'); put(S, live, `items.${n}.required`, true); put(S, live, `items.${n}.timeoutMinutes`, 7); put(S, live, `items.${n}.slowAfterMinutes`, 6); if (i.fix) put(S, live, `items.${n}.fix.label`, 'New'); });
const mine = new Set([...shown.map(p => '/' + p.replace('.', '/')), ...S.items.flatMap((i, n) => ['name', 'help', 'slowNote', 'required', 'timeoutMinutes', 'slowAfterMinutes', 'fix/label'].map(k => `/items/${n}/${k}`))]);
const rest = o => flat(o).filter(l => !mine.has(l.slice(0, l.indexOf('=')))).join('\n');
return [rest(S) === rest(live), rest(live).length > 100];
'@
            Assert-Equal (Invoke-Rule $code $c) '[true,true]'
        }
    }
    It 'takes a setting out again the way it was found' -Skip:(-not $node) {
        $code = @'
const start = JSON.stringify(S), said = [];
for (const [p, v] of [['words.close', 'Shut'], ['brand.stuckTitle', 'Late'], ['brand.theme', 'dark'], ['items.3.slowNote', 'Slow']]) { put(S, live, p, v); put(S, live, p, p === 'brand.theme' ? 'auto' : ''); said.push(JSON.stringify(S) === start); }
put(S, live, 'accept.allowDecline', false); said.push('allowDecline' in S.accept); return said;
'@
        Assert-Equal (Invoke-Rule $code $builtIn) '[true,true,true,true,false]'
    }
    It 'keeps a setting that was written down as off' -Skip:(-not $node) {
        $c = $builtIn | ConvertFrom-Json; $c.accept.allowDecline = $false; $c.accept.declineReasonMin = 0
        Assert-Equal (Invoke-Rule "put(S, live, 'accept.allowDecline', true); put(S, live, 'accept.allowDecline', false); put(S, live, 'accept.declineReasonMin', 9); put(S, live, 'accept.declineReasonMin', 0); return JSON.stringify(S) === JSON.stringify(live)" ($c | ConvertTo-Json -Depth 20)) 'true'
    }
}

Describe 'Builder page: words' {
    New-Root
    It 'knows exactly the words the window knows' -Skip:(-not $node) {
        Assert-Equal ((Invoke-Rule 'return Object.keys(OURS)' | ConvertFrom-Json) -join ' ') ($wordNames -join ' ')
        Assert-Equal (($schema.properties.words.properties.PSObject.Properties.Name | Sort-Object) -join ' ') (($wordNames | Sort-Object) -join ' ')
    }
    # The window with changeable words comes from another change. Until it is in this folder there is nothing to compare with.
    $window = [IO.File]::ReadAllText("$root\Client\Touchdown.Window.ps1"); $hasWords = $window -match "youTitle = '"
    It 'shows our own wording the way the window writes it' -Skip:(-not $node -or -not $hasWords) {
        $ours = Invoke-Rule 'return OURS' | ConvertFrom-Json
        foreach ($w in $wordNames) {
            $m = [regex]::Match($window, "(?<![\w'])$w = (?:'((?:[^']|'')*)'|`"([^`"]*)`")"); Assert-True $m.Success "$w is not in the window"
            Assert-Equal $ours.$w $(if ($m.Groups[1].Success) { $m.Groups[1].Value.Replace("''", "'") } else { $m.Groups[2].Value }) $w
        }
    }
    It 'takes an emptied word out, and the whole group when it was the last one' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "put(S, live, 'words.accept', ''); return S.words") '{"youTitle":"Your turn"}'
        Assert-Equal (Invoke-Rule "put(S, live, 'words.accept', 'Yes'); const a = copy(S.words); put(S, live, 'words.accept', ''); return [a, 'words' in S]" $builtIn) '[{"accept":"Yes"},false]'
    }
    It 'takes hidden characters out of a line and keeps the line breaks of the policy' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule 'return [clean("a\tb\u0000c\r\nd"), clean("a\r\nb\u0007c\td", true)]') '["a b c d","a\nbc\td"]'
    }
    It 'shows text from the server as text' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule 'return [esc(`<img src=x onerror="a()">&\u0027\u0060`), esc(null), esc(0)]') '["&#60;img src=x onerror=&#34;a()&#34;&#62;&#38;&#39;&#96;","","0"]'
    }
}

Describe 'Builder page: apps' {
    New-Root
    It 'adds every kind, in a form computers accept' -Skip:(-not $node) {
        $code = @'
const a = [addApp(S, 'Google Chrome', 'app', ' Google Chrome* ', true, 'Browser'), addApp(S, 'Google Chrome', 'process', 'chrome.exe', false, ''), addApp(S, 'ToString', 'service', 'CSFalconService', false, ''), addApp(S, '\u00c9t\u00e9 & Co!', 'appx', 'Contoso.App', false, ''), addApp(S, '\u65e5\u672c', 'process', 'x', false, '')];
return { ids: a.map(i => i.id), first: a[0], second: a[1], all: S, wrong: problems(S) };
'@
        $r = Invoke-Rule $code | ConvertFrom-Json
        Assert-Equal ($r.ids -join ' ') 'google-chrome google-chrome-2 tostring-app e-te-co app'
        Assert-Equal ($r.first | ConvertTo-Json -Compress) '{"id":"google-chrome","name":"Google Chrome","help":"Browser","required":true,"timeoutMinutes":60,"check":{"type":"app","name":"Google Chrome*"}}'
        Assert-Equal $r.second.check.name 'chrome'; Assert-Equal @($r.wrong).Count 0
        Test-Made ($r.all | ConvertTo-Json -Depth 20)
    }
    It 'refuses names a computer would refuse' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "return [badCheck('app', 'Chrome*'), badCheck('app', ''), badCheck('app', '*'), badCheck('process', 'chr*'), badCheck('service', 'A/B'), badCheck('process', 'x'.repeat(101)), badCheck('appx', 'x'.repeat(261))].map(x => !!x)") '[false,true,true,true,true,true,true]'
    }
    It 'moves and removes apps without touching the others' -Skip:(-not $node) {
        $code = @'
const [first] = S.items.splice(0, 1); S.items.push(first); const gone = S.items.splice(1, 1)[0].name;
const by = l => Object.fromEntries(l.map(i => [i.id, i])), was = by(live.items); return { same: S.items.every(i => JSON.stringify(i) === JSON.stringify(was[i.id])), said: changes(S, live).map(c => c[0]), gone, all: S };
'@
        $r = Invoke-Rule $code | ConvertFrom-Json
        Assert-True $r.same; Assert-Equal ($r.said -join ' | ') "$($r.gone) | Order of the apps"; Test-Made ($r.all | ConvertTo-Json -Depth 20)
    }
    It 'only lets a button that opens one web page be changed' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule 'return S.items.filter(webButton).map(i => i.id)') '["web"]'
        Assert-Equal (Invoke-Rule "S.items.at(-1).fix.open[0] = 'http://a.example'; const a = problems(S).length; S.items.at(-1).fix.open[0] = 'https://a.example'; return [a, problems(S).length]") '[1,0]'
    }
}

Describe 'Builder page: limits' {
    It 'has the same limits as the checklist file' -Skip:(-not $node) {
        $limit = Invoke-Rule 'return { MAX, RANGE, MOST, picture: PICTURE.source }' | ConvertFrom-Json
        $find = {
            param($path) $at = $schema
            foreach ($k in $path -split '\.') { $at = if ($k -eq 'items' -and $at -eq $schema) { $schema.definitions.item } else { $at.properties.$k } }
            $at
        }
        foreach ($p in $limit.MAX.PSObject.Properties) { Assert-Equal $p.Value (& $find $p.Name).maxLength $p.Name }
        foreach ($p in $limit.RANGE.PSObject.Properties) { $s = & $find $p.Name; Assert-Equal ($p.Value -join ' ') "$($s.minimum) $($s.maximum)" $p.Name }
        Assert-Equal $limit.MOST.items $schema.properties.items.maxItems; Assert-Equal $limit.MOST.policy $schema.properties.accept.properties.text.maxLength; Assert-Equal $limit.MOST.sentence $schema.properties.accept.else.properties.text.maxLength
        Assert-Equal $limit.MOST.word $schema.definitions.word.maxLength; Assert-Equal $limit.MOST.checklist $script:MaxChecklistBytes
        Assert-Equal $limit.MOST.picture $schema.definitions.picture.maxLength; Assert-Equal $limit.picture.Replace('\/', '/') $schema.definitions.picture.pattern
        foreach ($p in 'logo', 'logoDark', 'icon') { Assert-Equal $schema.properties.brand.properties.$p.'$ref' '#/definitions/picture' }
    }
    It 'stops what cannot be published' -Skip:(-not $node) {
        $code = @'
const tries = [o => o.brand.company = ' ', o => o.brand.title = '', o => o.brand.accent = 'red', o => o.brand.logo = 'data:image/svg+xml;base64,AA==', o => o.brand.ticketUrl = 'https://CHANGE-ME.example', o => o.brand.ticketUrl = 'http://a.example', o => o.brand.ticketUrl = 'https://me:pw@a.example',
  o => o.items.forEach(i => i.required = false), o => o.items[0].name = '', o => o.items[0].fix.label = ' ', o => delete o.accept.linkUrl, o => o.accept.text = '', o => o.accept.text = 'x'.repeat(201), o => { while (o.items.length < 31) addApp(o, 'A', 'app', 'A', false, ''); }];
return [problems(live).length, ...tries.map(t => { const o = copy(live); t(o); return problems(o).length; })];
'@
        Assert-Equal (Invoke-Rule $code) "[0,$((@(1) * 14) -join ',')]"
    }
    It 'makes a typed policy and a switched off policy computers accept' -Skip:(-not $node) {
        New-Root
        Test-Made (Invoke-Rule "S.accept.mode = 'text'; S.accept.text = 'Line one\nLine two'; return problems(S).length ? 'wrong' : S")
        Test-Made (Invoke-Rule 'delete S.accept; return problems(S).length ? "wrong" : S')
        Test-Made (Invoke-Rule "for (const k in OURS) put(S, live, 'words.' + k, 'New'); for (const k in MAX) if (/^(brand|accept)/.test(k) && !/Url/.test(k)) put(S, live, k, 'x'.repeat(MAX[k])); for (const k in RANGE) if (!/^items/.test(k)) put(S, live, k, RANGE[k][0]); return problems(S).length ? 'wrong' : S")
    }
}

Describe 'Builder page: list of changes' {
    It 'says what changes in plain words' -Skip:(-not $node) {
        $code = @'
put(S, live, 'brand.title', 'Hello'); put(S, live, 'brand.theme', 'light'); put(S, live, 'words.accept', ''); put(S, live, 'words.close', 'Shut'); put(S, live, 'accept.allowDecline', false); put(S, live, 'timing.checkSeconds', 9); put(S, live, 'brand.logo', '');
S.items[0].required = false; S.items.pop(); addApp(S, 'Chrome', 'app', 'Google Chrome', true, ''); return changes(S, live).map(c => c.join(': ').replace('\u2192', '>').replace(/[\u201c\u201d]/g, '"'));
'@
        $want = 'Heading while installing: Finishing your setup > Hello', 'Light or dark: always dark > always light', 'Logo: Removed', 'Logo: a picture > nothing', 'Wording of "Accept": I agree > our wording', 'Wording of "Close": our wording > Shut', 'Decline button: on > off', 'Seconds between checks: 5 seconds > 9 seconds', 'Company Portal: required: on > off', 'Chrome: Added. Installed app: Google Chrome', 'Training: Removed'
        $got = Invoke-Rule $code | ConvertFrom-Json
        foreach ($g in $got) { Assert-True ($g -cin $want) $g }; Assert-Equal @($got).Count 10
    }
    It 'also names settings it does not show, and never leaves a change out' -Skip:(-not $node) {
        $code = "S.messages.failed.title = 'x'; S.startTasks = []; S.later = 1; S.brand.font = 'Small'; S.items[0].color = 'blue'; delete S.accept; return changes(S, live).map(c => c[0])"
        Assert-Equal ((Invoke-Rule $code $futureText | ConvertFrom-Json | Sort-Object) -join ' | ') ((@('Another setting (brand.font)', 'Policy', 'Company Portal: another setting (color)', 'Wording of the messages to IT', 'Tasks started at sign-in', 'Another setting (later)') | Sort-Object) -join ' | ')
    }
}

Describe 'Builder page: two admins, and going back' {
    New-Root
    It 'keeps both when someone else published first' -Skip:(-not $node) {
        $code = @'
const now = copy(live); now.brand.support = 'Call us'; now.messages.failed.title = 'Theirs'; now.brand.title = 'Theirs'; addApp(now, 'Theirs', 'app', 'Theirs', false, ''); now.items[1].help = 'Theirs'; now.items.splice(2, 1); now.startTasks = [];
put(S, live, 'brand.title', 'Mine'); put(S, live, 'words.youTitle', ''); addApp(S, 'Mine', 'app', 'Mine', false, ''); S.items[1].name = 'Mine'; S.items.push(S.items.shift());
const m = merge(live, S, now); return { title: m.brand.title, support: m.brand.support, message: m.messages.failed.title, words: m.words, one: m.items.find(i => i.id === live.items[1].id), gone: !m.items.some(i => i.id === live.items[2].id), both: ['mine', 'theirs'].every(x => m.items.some(i => i.id === x)), order: m.items.findIndex(i => i.id === live.items[0].id) > 1, tasks: m.startTasks.length, all: m };
'@
        $r = Invoke-Rule $code | ConvertFrom-Json
        Assert-Equal "$($r.title), $($r.support), $($r.message), $($r.one.name), $($r.one.help), $($r.tasks)" 'Mine, Call us, Theirs, Mine, Theirs, 0'
        Assert-Equal ($r.words | ConvertTo-Json -Compress) '{"accept":"I agree"}'; Assert-True ($r.gone -and $r.both -and $r.order); Test-Made ($r.all | ConvertTo-Json -Depth 20)
    }
    It 'warns the first time a setting is used that older computers cannot read, and not after that' -Skip:(-not $node) {
        $code = "const say = (p, v) => { const o = copy(live); put(o, live, p, v); return firstNew(o, live); }; return [firstNew(live, live), say('brand.title', 'a'), say('words.close', 'a'), say('brand.theme', 'dark'), say('brand.logo', 'x'), say('brand.logoDark', 'x'), say('brand.icon', 'x')]"
        Assert-Equal (Invoke-Rule $code $builtIn) '[false,false,true,true,true,true,true]'
        Assert-Equal (Invoke-Rule $code) '[false,false,false,false,false,false,false]'
    }
    It 'does not mix a typed policy with a linked one' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "const now = copy(live); now.accept.title = 'Theirs'; S.accept = { mode: 'text', text: 'Typed' }; return merge(live, S, now).accept") '{"mode":"text","text":"Typed"}'
    }
    It 'takes an older checklist back with the relay address and version of now' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "const was = copy(live); was.relayUrl = 'https://old.example'; was.version = '0.0.1'; was.brand.title = 'Old'; const o = older(was, live); return [o.relayUrl === live.relayUrl, o.version === live.version, o.brand.title]") '[true,true,"Old"]'
    }
}

Describe 'Builder page: people' {
    It 'needs one person who is an admin' -Skip:(-not $node) {
        $code = "const p = (kind, role, name = 'a') => ({ kind, role, name }); return [[p('user', 'admin')], [p('group', 'admin')], [p('user', 'viewer')], [], [p('user', 'admin'), p('group', 'viewer', ' ')], Array(201).fill(p('user', 'admin'))].map(people => peopleProblems({ people }).length)"
        Assert-Equal (Invoke-Rule $code) '[0,1,1,1,1,1]'
    }
    It 'sees when someone else changed the list, but not when the server only filled in a number' -Skip:(-not $node) {
        $code = "const l = (...p) => ({ people: p.map(([name, role, id, kind = 'user']) => ({ name, role, kind, id })) }), a = l(['a', 'admin', '']); return [l(['a', 'admin', '1']), l(['a', 'viewer', '']), l(['a', 'admin', ''], ['b', 'viewer', '']), l()].map(x => same(who(x), who(a)))"
        Assert-Equal (Invoke-Rule $code) '[true,false,false,false]'
    }
    It 'has two roles, Admin and Viewer, and no other' {
        $roles = [regex]::Match($page, '(?s)const ROLES = \[.*?\];').Value
        Assert-Equal (([regex]::Matches($roles, "\['(\w+)'") | ForEach-Object { $_.Groups[1].Value }) -join ' ') 'admin viewer'
        foreach ($t in $page, $board, $server) { Assert-True ($t -notmatch "viewerRecords|role:? ?[=:]+ ?['""]records") }
    }
}

Describe 'Builder page: safety' {
    It 'loads nothing from another site' {
        foreach ($t in $page, $board) { Assert-True ($t -notmatch '(?i)<script[^>]+src|<link|<img|<iframe|@import' -and $t -cnotmatch '[:\s]url\(') }
        Assert-True ($page -notmatch '(?i)(fetch|import|WebSocket)\(\s*[''"`]https?:')
        Assert-True ($page -notmatch '\beval\(|new Function|document\.write|insertAdjacentHTML')
    }
    It 'sends the header the server asks for' { Assert-True ($page -match "'x-touchdown': '1'") }
    It 'shows records only to admins on the live page, and stays as it was when it cannot ask' -Skip:(-not $node) {
        $who = [regex]::Match($board, '(?s)async function whoAmI\(\) \{.*?\r?\n\}').Value; Assert-True $who 'whoAmI is not where the test looks'
        $code = @"
let records, link; const `$ = () => link, draw = () => {};
$who
(async () => { const out = []; for (const a of ['{"name":"a","role":"admin"}', '{"name":"a","role":"viewer"}', '{"role":"boss"}', 'null', 'x', 500, 0]) {
  records = true; link = { hidden: true }; globalThis.fetch = async () => { if (!a) throw new Error('down'); return new Response(typeof a === 'string' ? a : '', { status: typeof a === 'string' ? 200 : a }); };
  await whoAmI(); out.push((records ? 'records' : 'none') + (link.hidden ? '' : '+link')); } console.log(out.join(' ')); })();
"@
        Assert-Equal ($code | & $node -) 'records+link none records records records records records'
    }
    It 'keeps the record link and the reason when an instant update comes without them' -Skip:(-not $node) {
        $code = [regex]::Match($board, '(?s)// <merge>.*?// </merge>').Value + @'

const at = '2026-12-19T15:05:00Z', no = (recordId, timeUtc = at, type = 'declined') => ({ type, timeUtc, recordId }), run = (lastSeq, decision, log) => ({ runId: 'a', startedUtc: at, lastSeq, newsSeq: lastSeq, at: 0, decision, ...(log ? { log } : {}) });
const line = (seq, detail) => ({ seq, detail, type: 'declined' }), known = run(5, no('TD-1'), [line(5, 'Why')]);
const push = (d, seq = 6, log = []) => mergePush([known], { run: run(seq, d), log, previousSeq: 5 }, 1).runs[0], out = [];
out.push(push(no('')).decision.recordId, push(no('', '2026-12-19T15:05:00.000Z')).decision.recordId, push(no('', '2026-12-19T16:00:00Z')).decision.recordId === '', push(no('', at, 'accepted')).decision.recordId === '', push(no(''), 6, [line(5, '')]).log[0].detail, known.decision.recordId);
const early = { ...run(6, no(''), [line(6, '')]), at: 2 };
out.push(mergeLoad([early], [run(5, no('TD-1'))], 1)[0].decision.recordId, mergeLoad([early], [run(6, no('TD-2'), [line(6, 'Why')])], 1)[0].log[0].detail, mergeLoad([early], [run(6, no('TD-2'))], 1)[0].decision.recordId);
console.log(out.join(' '));
'@
        Assert-Equal ($code | & $node -) 'TD-1 TD-1 true true Why TD-1 TD-1 Why TD-2'
    }
    It 'has scripts without mistakes' -Skip:(-not $node) {
        foreach ($t in $page, $board) { $f = "$TestDrive\page.js"; [IO.File]::WriteAllText($f, [regex]::Match($t, '(?s)<script>(.*)</script>').Groups[1].Value); $said = & $node --check $f 2>&1; Assert-Equal $LASTEXITCODE 0 "$said" }
        $said = & $node --check "$root\Dev\Start-DevBuilder.mjs" 2>&1; Assert-Equal $LASTEXITCODE 0 "$said"
    }
}

Describe 'Pretend server' {
    It 'answers like the real one, for an admin and for a viewer' -Skip:(-not $node) {
        $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
        $run = Start-Process $node -ArgumentList "`"$root\Dev\Start-DevBuilder.mjs`"", $port -PassThru -WindowStyle Hidden
        try {
            $at = "http://127.0.0.1:$port"; $safe = @{ 'x-touchdown' = '1'; Origin = $at }
            for ($i = 0; $i -lt 100; $i++) { try { [void](Invoke-WebRequest "$at/api/me" -TimeoutSec 1); break } catch { Start-Sleep -Milliseconds 100 } }
            $ask = { param($Path, $Body, $Headers = $safe) if ($Body) { Invoke-WebRequest "$at$Path" -Method Post -Body ($Body | ConvertTo-Json -Depth 20) -ContentType 'application/json' -Headers $Headers -SkipHttpErrorCheck } else { Invoke-WebRequest "$at$Path" -SkipHttpErrorCheck -MaximumRedirection 0 -ErrorAction SilentlyContinue } }
            $me = (& $ask '/api/me').Content | ConvertFrom-Json; Assert-Equal $me.role 'admin'; Assert-Equal (($me.PSObject.Properties.Name | Sort-Object) -join ' ') 'name role'
            $b = (& $ask '/api/builder').Content | ConvertFrom-Json; $b.checklist.brand.title = 'New'
            Assert-Equal (& $ask '/api/builder/publish' @{ checklist = $b.checklist; etag = $b.etag } @{ Origin = $at }).StatusCode 403
            Assert-Equal (& $ask '/api/builder/publish' @{ checklist = $b.checklist; etag = $b.etag }).StatusCode 200
            Assert-Equal (& $ask '/api/builder/publish' @{ checklist = $b.checklist; etag = $b.etag }).StatusCode 409
            Assert-Equal (& $ask '/api/builder/access' @{ access = @{ people = @() } }).StatusCode 400
            Assert-Equal (& $ask '/api/builder/access' @{ access = $b.access; etag = 'old' }).StatusCode 409; Assert-Equal (& $ask '/api/builder/access' @{ access = $b.access; etag = $b.accessEtag }).StatusCode 200
            Assert-True ((& $ask '/live').Content -match 'TD-2026.*my manager')
            $v = $b.versions[0]; Assert-True $v.current; Assert-Equal (& $ask "/api/builder/version?name=$($v.name)").StatusCode 200
            [void](& $ask '/board?as=viewer')
            Assert-Equal ((& $ask '/api/me').Content | ConvertFrom-Json).role 'viewer'
            foreach ($p in '/api/builder', '/record/TD-202612-00000000000000000002') { Assert-Equal (& $ask $p).StatusCode 403 $p }
            Assert-Equal (& $ask '/api/builder/publish' @{ checklist = $b.checklist; etag = 'x' }).StatusCode 403
            Assert-True ((& $ask '/live').Content -notmatch 'TD-2026|my manager'); Assert-Equal (& $ask '/builder').StatusCode 302
        } finally { Stop-Process -Id $run.Id -ErrorAction SilentlyContinue }
    }
}
