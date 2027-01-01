# The Configurator, where an admin changes Touchdown. Run with PowerShell 7. The page's own rules run in Node, and what they make is checked with the code computers use.
# The server behind it is in Builder.Tests.ps1.
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\Assert.ps1"; . "$root\Client\Touchdown.Checks.ps1"; . "$root\Client\Touchdown.Config.ps1"
Set-StrictMode -Off
$node = (Get-Command node -ErrorAction SilentlyContinue).Source
$page = [IO.File]::ReadAllText("$root\LiveView\Builder\index.html")
function Get-Part([string]$Name) { [regex]::Match($page, "(?s)// <$Name>.*?// </$Name>").Value }
$rules = Get-Part 'rules'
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

Describe 'Configurator: what it does not show stays as it was' {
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

Describe 'Configurator: words' {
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
}

Describe 'Configurator: apps from Intune' {
    New-Root
    It 'finds apps by every word in the name or the publisher' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "const l = [{name:'Contoso VPN',publisher:'Contoso IT'},{name:'Reader',publisher:'Fabrikam'},{name:'a.b',publisher:''}]; return ['', ' vpn CONTOSO', 'fabrikam reader', 'vpn reader', '.', '('].map(q => findIn(l, q).length)") '[3,1,1,0,1,0]'
    }
    It 'adds what the server filled in, and computers accept it' -Skip:(-not $node) {
        $code = @'
const P = (name, info, more = {}) => ({ app: { name }, info, must: true, kind: 'app', look: '', choice: -1, fine: false, ...more }), ready = check => ({ need: 'ready', check, choices: [] });
const all = [P('Contoso VPN', ready({ type: 'file', path: '%ProgramFiles%\\Contoso\\vpn.exe', minVersion: '4.2' })), P('Reader', ready({ type: 'msi', code: '{7C1E0A52-3B4D-4F6A-9D21-5E8F0B6A1C34}' })), P('Codecs', { need: 'choose', choices: [{ check: { type: 'registry', path: 'HKLM:\\SOFTWARE\\Litware', name: 'Installed', equals: '1' } }] }, { choice: 0, must: false }),
  P('Notes ' + 'x'.repeat(90), { need: 'fill', choices: [] }, { kind: 'process', look: ' notes.exe ' })];
return { missing: all.map(p => missing(p, S.items)), made: all.map(p => copy(addPicked(S, p))), all: S, wrong: problems(S) };
'@
        $r = Invoke-Rule $code | ConvertFrom-Json; Assert-Equal ($r.missing -join '') ''; Assert-Equal @($r.wrong).Count 0; Assert-Equal $r.made[3].name.Length 60; Assert-Equal $r.made[3].check.name 'notes'; Assert-Equal $r.made[2].required $false
        Assert-Equal ($r.made[0] | ConvertTo-Json -Compress) '{"id":"contoso-vpn","name":"Contoso VPN","required":true,"timeoutMinutes":60,"check":{"type":"file","path":"%ProgramFiles%\\Contoso\\vpn.exe","minVersion":"4.2"}}'
        Test-Made ($r.all | ConvertTo-Json -Depth 20)
    }
    It 'asks for what is missing, and never adds the same check twice' -Skip:(-not $node) {
        $r = Invoke-Rule "const P = (info, more = {}) => ({ app: { name: 'X' }, info, kind: 'app', look: '', choice: -1, fine: false, ...more }), have = S.items.find(i => i.check.type === 'app'); return [P({ need: 'choose', choices: [{}] }), P({ need: 'confirm', check: { type: 'app', name: 'New' } }), P({ need: 'confirm', check: { type: 'app', name: 'New' } }, { fine: true }), P({ need: 'fill' }), P({ need: 'ready', check: copy(have.check) })].map(p => missing(p, S.items))" | ConvertFrom-Json
        Assert-Equal $r[0] 'Choose what Touchdown looks for.'; Assert-True ($r[1] -like 'Say if this is fine*'); Assert-Equal $r[2] ''; Assert-True ([bool]$r[3]) 'a name is needed'; Assert-True ($r[4] -like '* on your list looks for the same thing.')
    }
    It 'says in words what Touchdown looks for' -Skip:(-not $node) {
        $r = Invoke-Rule "return [{ type: 'file', path: 'C:\\a.exe', minVersion: '2' }, { type: 'msi', code: '{1}' }, { type: 'registry', path: 'HKLM:\\A', name: 'B', equals: '1' }, { type: 'registry', path: 'HKLM:\\A' }].map(looks)" | ConvertFrom-Json
        Assert-Equal ($r -join '|') 'Touchdown looks for C:\a.exe, version 2 or newer.|Touchdown looks for the product code {1}.|Touchdown looks for the registry setting HKLM:\A\B with the value "1".|Touchdown looks for the registry setting HKLM:\A.'
    }
    It 'shows the whole value a check compares with, and says when the list is not ready yet' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "return looks({ type: 'registry', path: 'HKLM:\\A', name: 'Serial', equals: 'AB12-' + 'x'.repeat(190) })" | ConvertFrom-Json) "Touchdown looks for the registry setting HKLM:\A\Serial with the value `"AB12-$('x' * 190)`"."
        foreach ($t in "if (n?.need === 'confirm') mid = [el('p', '', need + looks(n.check) + late(n)), el('p', 'need', n.why)", "looks(n.choices[p.choice].check) + late(n.choices[p.choice])", 'F.reading = r.reading === true', 'The list of apps is not ready yet') { Assert-True $page.Contains($t) $t }
    }
    It 'only shows pictures that are PNG or JPEG data, and names the right like Setup does' {
        Assert-True $page.Contains('/^data:image\/(png|jpeg);base64,[A-Za-z0-9+/=]+$/.test(src)'); $setup = [IO.File]::ReadAllText("$root\Azure\Touchdown.Setup.ps1") + [IO.File]::ReadAllText("$root\Azure\Touchdown.Deploy.ps1")
        foreach ($t in 'DeviceManagementApps.Read.All', 'Look up apps in Intune') { Assert-True ($page.Contains($t) -and $setup.Contains($t)) $t }
    }
}

Describe 'Configurator: apps' {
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

Describe 'Configurator: limits' {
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

Describe 'Configurator: list of changes' {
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

Describe 'Configurator: two admins, and going back' {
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
    It 'keeps what both did to the same list of words, and its order' -Skip:(-not $node) {
        $code = @'
const m = (b, a, n) => merge(b.split(''), a.split(''), n.split('')).join(''), box = (b, a, n) => merge(...[b, a, n].map(l => l.split('').map(id => ({ id })))).map(x => x.id).join('');
return [m('ab', 'abc', 'abd').split('').sort().join(''), m('abc', 'ab', 'bc'), m('ab', '', 'abc'), m('ab', 'ab', ''), m('ab', 'abc', 'abc'), m('abcd', 'bacd', 'abdc'), box('abcd', 'bacd', 'abdc'), box('abc', 'cab', 'axbc'), box('abc', 'ab', 'xabc'), merge(undefined, ['a'], ['b']).sort(),
  merge({ open: ['https://a'] }, { open: ['https://b'] }, { open: ['https://c'] }).open];
'@
        $r = Invoke-Rule $code | ConvertFrom-Json
        Assert-Equal ($r[0..4] -join ',') 'abcd,b,c,,abc'; foreach ($o in $r[5], $r[6]) { Assert-True ($o.IndexOf('b') -lt $o.IndexOf('a') -and $o.IndexOf('d') -lt $o.IndexOf('c') -and $o.Length -eq 4) "both moves stay: $o" }
        Assert-Equal "$($r[7]),$($r[8]),$($r[9] -join '+'),$($r[10] -join '+')" 'caxb,xab,a+b,https://b'          # a button has one address, so two of them are never mixed
    }
    It 'keeps the alert, the left out part and the address the other admin added to the same place' -Skip:(-not $node) {
        $code = @'
const $ = () => null, said = [], halt = (...t) => said.push(t.join(' ')), show = () => {}, form = show, trouble = show, say = show; let tab = 'alerts', busy = '', hook = null, shut = false, alerts = null, alertsBad = null, alertsAsked = 0, E = null, E0 = null, pickEach = false, linkGone = false, news = {}, refusedPlace = [], alertType = 'failed', alertAs = 'teams', sent = null;
const place = (types, hide, mention) => ({ id: 'a', name: 'IT', kind: 'teams', types, hide, mention, details: true }), newest = place(['failed', 'quiet'], ['apps', 'timing'], ['ann@contoso.example', 'bo@contoso.example']);
const ask = async (path, body) => { if (!body) return { places: [newest], etag: '2' }; if (body.etag === '1') throw { why: 'newer' }; sent = body.place; return { places: [body.place], etag: '3', id: 'a' }; };
//CODE
(async () => { const was = place(['failed', 'overdue'], ['apps'], ['ann@contoso.example']); takeAlerts({ places: [was], etag: '1' }); openPlace(toEdit(was)); E.types = ['failed', 'overdue', 'started']; E.hide = ['apps', 'scripts']; E.who += ', cy@contoso.example'; await savePlace(); if (sent) throw 'sent too early'; await savePlace(); console.log(JSON.stringify([sent.types, sent.hide, sent.mention].map(l => l.sort()))); })();
'@
        $part = (Get-Part 'alerts') -replace 'const focusOn = [^\n]+', ''; $got = "$rules`n$($code.Replace('//CODE', "$part`nconst focusOn = () => {};"))" | & $node - 2>&1; Assert-Equal $LASTEXITCODE 0 "$got"
        Assert-Equal "$got" '[["failed","quiet","started"],["apps","scripts","timing"],["ann@contoso.example","bo@contoso.example","cy@contoso.example"]]'
    }
    It 'keeps what is typed in the add forms when the page is drawn again' {
        foreach ($m in '(addBox ||= addForm(self))', '(finder?.box || findBox())', 'whoBox ||= addWho()', "refusedPeople = []; whoBox = null; opened.add('more-who')", 'e.setSelectionRange(from, to)') { Assert-True ($page.Contains($m)) $m }
    }
    It 'warns the first time a setting is used that older computers cannot read, and not after that' -Skip:(-not $node) {
        $code = "const say = (p, v) => { const o = copy(live); put(o, live, p, v); return firstNew(o, live); }; return [firstNew(live, live), say('brand.title', 'a'), say('words.close', 'a'), say('brand.theme', 'dark'), say('brand.logo', 'x'), say('brand.logoDark', 'x'), say('brand.icon', 'x'), say('brand.glass', false)]"
        Assert-Equal (Invoke-Rule $code $builtIn) '[false,false,true,true,true,true,true,true]'
        Assert-Equal (Invoke-Rule $code) '[false,false,false,false,false,false,false,true]'          # the full one has everything but the see-through switch
    }
    It 'does not mix a typed policy with a linked one' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "const now = copy(live); now.accept.title = 'Theirs'; S.accept = { mode: 'text', text: 'Typed' }; return merge(live, S, now).accept") '{"mode":"text","text":"Typed"}'
    }
    It 'takes an older checklist back with the relay address and version of now' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "const was = copy(live); was.relayUrl = 'https://old.example'; was.version = '0.0.1'; was.brand.title = 'Old'; const o = older(was, live); return [o.relayUrl === live.relayUrl, o.version === live.version, o.brand.title]") '[true,true,"Old"]'
    }
}

Describe 'Configurator: people' {
    It 'needs one person who is an admin' -Skip:(-not $node) {
        $code = "const p = (kind, role, name = 'a') => ({ kind, role, name }); return [[p('user', 'admin')], [p('group', 'admin')], [p('user', 'viewer')], [], [p('user', 'admin'), p('group', 'viewer', ' ')], Array(201).fill(p('user', 'admin'))].map(people => peopleProblems({ people }).length)"
        Assert-Equal (Invoke-Rule $code) '[0,1,1,1,1,1]'
    }
    It 'sees when someone else changed the list, but not when the server only filled in a number' -Skip:(-not $node) {
        $code = "const l = (...p) => ({ people: p.map(([name, role, id, kind = 'user']) => ({ name, role, kind, id })) }), a = l(['a', 'admin', '']); return [l(['a', 'admin', '1']), l(['a', 'viewer', '']), l(['a', 'admin', ''], ['b', 'viewer', '']), l()].map(x => same(who(x), who(a)))"
        Assert-Equal (Invoke-Rule $code) '[true,false,false,false]'
    }
    It 'warns wherever a group has the admin role, because its owners decide who is in it' {
        Assert-True ($page.Contains("const OWNERS = 'The owners of this group decide who is in it'") -and $page.Contains("x.role === 'admin' ? el('small', '', OWNERS + '.') : null") -and $page.Contains("owners.hidden = kind.value !== 'group' || role.value !== 'admin'"))
    }
    It 'reminds an admin who leaves that another one must still work here' { Assert-True ($page -match "some\(x => isMe\(x\) && liveA\.people\.some\(y => tag\(y\) === tag\(x\) && y\.role === 'admin'\)\) \? 'Check that another admin on the list still works here") }
    It 'has two roles, Admin and Viewer, and no other' {
        $roles = [regex]::Match($page, '(?s)const ROLES = \[.*?\];').Value
        Assert-Equal (([regex]::Matches($roles, "\['(\w+)'") | ForEach-Object { $_.Groups[1].Value }) -join ' ') 'admin viewer'
        Assert-True ($page -notmatch "viewerRecords|role:? ?[=:]+ ?['""]records")
    }
}

# The nine alerts as the pretend server has them. They were made by the real Get-TdMessage from a made-up run.
Import-Module "$root\Relay\Modules\Touchdown.Relay" -Force
$sampleText = [IO.File]::ReadAllText("$root\Dev\sample-alerts.json"); $sample = $sampleText | ConvertFrom-Json -DateKind String
$alertCode = Get-Part 'alerts'
$hideNames = 'applications', 'afterSignIn', 'scripts', 'security', 'policy', 'timing', 'computer'
function ConvertTo-Message {
    <# A message from the file, the way Get-TdMessage gives it, without the groups that are left out. #>
    param($From, [string[]]$Hide)
    $table = { param($o) $t = [ordered]@{}; foreach ($p in $o.PSObject.Properties) { $t[$p.Name] = $p.Value }; $t }
    $m = $From | Select-Object *; $m.Links = & $table $m.Links
    $m.Groups = @($m.Groups | Where-Object { $_.Key -eq 'attention' -or $_.Key -notin $Hide } | ForEach-Object { [pscustomobject]@{ Title = $_.Title; Rows = (& $table $_.Rows); More = $_.More } }); $m
}
Describe 'Configurator: alerts' {
    It 'sees a wrong link before it is sent, and never repeats it' -Skip:(-not $node) {
        $code = @'
const t = 'https://prod-0.westus.logic.azure.com:443/workflows/made-up/triggers/manual/paths/invoke?sig=made-up', s = 'https://hooks.slack.com/services/T000/B000/made-up';
const good = [['teams', t], ['teams', 'https://made-up.0.environment.api.powerplatform.com/powerautomate/x'], ['teams', 'https://made-up.logic.azure.us/x'], ['teams', 'https://x.y.api.gov.powerplatform.microsoft.us/a'], ['teams', 'https://x.api.appsplatform.us/a'], ['slack', s], ['slack', 'https://hooks.slack-gov.com/workflows/x'], ['slack', 'https://hooks.slack.com/triggers/x']];
const wrong = [['teams', ''], ['teams', 'https://made-up.webhook.office.com/webhookb2/x'], ['teams', 'https://made-up.api.powerplatform.us/x'], ['teams', t.replace('https', 'http')], ['teams', 'https://teams.microsoft.com/l/channel/19%3Amade-up/General'], ['teams', 'teams.microsoft.com/l/channel/x'], ['teams', s], ['slack', t], ['teams', 'https://evil.example/logic.azure.com'], ['teams', 'https://logic.azure.com.evil.example/x'], ['teams', 'https://evillogic.azure.com/x'], ['teams', 'https://hooks.logic.azure.com@evil.example/x'], ['teams', 'https://me:pw@a.logic.azure.com/x'], ['teams', 'https://a.logic.azure.com:8443/x'], ['teams', 'https://a.logic.azure.com/x#y'], ['teams', t + ' x'], ['teams', t + 'x'.repeat(2000)],
  ['slack', 'https://hooks.slack.com/'], ['slack', 'https://hooks.slack.com/other/x'], ['slack', 'https://contoso.slack.com/archives/C0'], ['slack', 'https://hooks.slack.com.evil.example/services/x'], ['slack', 'https://']];
return { good: good.map(x => badLink(...x)).join(''), silent: wrong.filter(x => !badLink(...x)), said: wrong.some(([k, u]) => u && badLink(k, u).includes(u) && u !== 'https://'), channel: badLink(...wrong[4]) };
'@
        $r = Invoke-Rule $code | ConvertFrom-Json
        Assert-Equal $r.good ''; Assert-Equal @($r.silent).Count 0 "$($r.silent)"; Assert-Equal $r.said $false; Assert-True ($r.channel -match 'address of the channel')
    }
    It 'gives a place back exactly when nothing was changed, and only settings that belong to its kind' -Skip:(-not $node) {
        $code = @'
const base = { types: ['failed'], details: false, hide: ['timing'] }, all = [{ id: 'a', name: 'A', kind: 'teams', ...base, mention: ['a@contoso.example'] }, { id: 'b', name: 'B', kind: 'slack', ...base }, { id: 'c', name: 'C', kind: 'email', ...base, types: ['daily'], from: 'm@contoso.example', to: ['a@contoso.example', 'b@contoso.example'], report: { every: 'week', day: 5, hour: 16, format: 'pdf', leaveOut: ['policy'] } }, { id: 'd', name: 'D', kind: 'email', ...base, types: ['daily'], from: 'm@contoso.example', to: ['a@contoso.example'] }];
const moved = { ...toEdit(all[0]), id: '', kind: 'slack' }; return [all.map(p => same(toPlace(toEdit(p)), p)), Object.keys(toPlace(moved)), mails(' a@x.example;b@x.example\n a@x.example, ')];
'@
        Assert-Equal (Invoke-Rule $code) '[[true,true,true,true],["name","kind","types","details","hide"],["a@x.example","b@x.example"]]'
    }
    It 'says what still has to be filled in' -Skip:(-not $node) {
        $code = @'
const ok = 'https://a.logic.azure.com/x', e = more => ({ id: 'a', kind: 'teams', name: 'A', types: ['failed'], details: true, hide: [], who: '', ...more }), many = n => Array.from({ length: n }, (_, i) => `p${i}@contoso.example`).join();
return [[e(), ''], [e({ id: '' }), ''], [e({ id: '' }), ok], [e(), 'x'], [e({ name: ' ' }), ''], [e({ name: 'x'.repeat(61) }), ''], [e({ types: [] }), ''], [e({ who: 'sam' }), ''], [e({ who: many(10) }), ''], [e({ who: many(11) }), ''], [e({ kind: 'slack', who: 'sam' }), ''], [e({ kind: 'email' }), ''], [e({ kind: 'email', who: many(20) }), ''], [e({ kind: 'email', who: many(21) }), '']].map(x => placeProblems(...x).map(p => p[1]).join());
'@
        Assert-Equal ((Invoke-Rule $code | ConvertFrom-Json) -join '|') '|hook||hook|alName|alName|alSet|alWho||alWho||alWho||alWho'
    }
    It 'has the same choices as the script' -Skip:(-not $node) {
        $code = "return SETS.map(s => [setOf({ types: [...s[2]].reverse(), details: s[0] !== 'hr' }), s[0]]).concat([[setOf({ types: ['accepted', 'declined'], details: true }), 'own'], [getsText({ types: ['started', 'daily'], details: false }), 'Autopilot enrollment started, Daily summary, without technical details'], [getsText({ types: ['accepted', 'declined'], details: false }), SETS[4][1]]]).every(x => x[0] === x[1])"
        Assert-Equal (Invoke-Rule $code) 'true'
        $script = [IO.File]::ReadAllText("$root\Azure\Add-TouchdownAlerts.ps1"); $sets = Invoke-Rule 'return SETS' | ConvertFrom-Json
        if ($script -cmatch "Types = [^}]*'quiet'") { foreach ($s in $sets) { Assert-True ($script.Contains("Types = '$($s[2] -join "', '")'")) "$($s[1])" } }          # the script learns about No contact in its own change
    }
    It 'says in one line how the report comes, and has the same columns and formats as the relay' -Skip:(-not $node) {
        $code = "const r = more => ({ kind: 'email', details: true, types: ['overdue', 'failed', 'quiet', 'daily'], report: { ...newReport(), ...more } }); return [getsText(r({ format: 'xlsx' })), getsText({ ...r({ every: 'day' }), types: ['daily'] }), COLS.map(c => c[0]).sort().join(), COLS.filter(c => c[2]).map(c => c[0]).sort().join(), FORMATS.map(f => f[0]).sort().join(), setOf(r())]"
        $tech, $all, $formats = & (Get-Module Touchdown.Relay) { , @($script:ReportTechnical | Sort-Object); , @($script:ReportParts | Sort-Object); , @($script:ReportFormats.Keys | Sort-Object) }; $low = { param($l) $x = [string[]]@($l); [Array]::Sort($x, [StringComparer]::Ordinal); $x -join ',' }
        Assert-Equal ((Invoke-Rule $code | ConvertFrom-Json) -join '|') "Failures only, report every Monday at 7:00 AM as Excel|Report every day at 7:00 AM|$(& $low $all)|$(& $low $tech)|$(& $low $formats)|bad"
    }
    It 'says every schedule in words, and gives a second email its own name' -Skip:(-not $node) {
        $code = "const s = r => reportSaid({ report: { ...newReport(), ...r } }); return [s({ hour: 0 }), s({ day: 7, hour: 12 }), s({ every: 'month', hour: 23, format: 'pdf' }), s({ every: 'day', hour: 13 }), reportSaid({})]"
        Assert-Equal ((Invoke-Rule $code | ConvertFrom-Json) -join '|') 'Report every Monday at 12:00 AM|Report every Sunday at 12:00 PM|Report on the 1st of every month at 11:00 PM as PDF|Report every day at 1:00 PM|Daily summary'
        Assert-True ($page.Contains('name: newName()') -and $page.Contains("['month', 'Every month']"))
    }
    It 'says which newer alerts a place from before does not get yet' -Skip:(-not $node) {
        $code = "return [['started', 'completed'], ['overdue', 'failed'], ['started', 'completed', 'overdue', 'failed'], ['started', 'completed', 'overdue', 'failed', 'quiet'], ['started', 'provisioned', 'continued', 'completed', 'overdue', 'failed'], ['started', 'completed', 'overdue', 'failed', 'quiet', 'accepted', 'declined'], ['started', 'provisioned', 'continued', 'completed'], ['failed']].map(types => getsText({ types, details: true }))"
        $want = 'Start and finish, but not Pre-provisioning completed or Setup resumed', 'Only problems, but not No contact', 'Start, finish and problems, but not Pre-provisioning completed, Setup resumed or No contact', 'Start, finish and problems, but not Pre-provisioning completed or Setup resumed', 'Start, finish and problems, but not No contact', 'Every alert, but not Pre-provisioning completed or Setup resumed', 'Start and finish', 'Setup failed'
        Assert-Equal ((Invoke-Rule $code | ConvertFrom-Json) -join '|') ($want -join '|')
    }
    It 'has a made-up example of all nine and of both ways to finish, with a name on every group' {
        Assert-Equal ($sample.PSObject.Properties.Name -join ' ') 'started provisioned continued completed problems overdue failed quiet accepted declined'
        foreach ($t in $sample.PSObject.Properties) { foreach ($v in 'full', 'plain') { foreach ($g in $t.Value.$v.Groups) { Assert-True ($g.Key -cin 'overview', 'attention' -or $g.Key -cin $hideNames) "$($t.Name) $($g.Title)" } } }
        foreach ($m in [regex]::Matches($sampleText, '[\w.-]+@[\w.-]+|https://[\w.-]+')) { Assert-True ($m.Value -match 'contoso\.example$|^https://intune\.microsoft\.com$') $m.Value }
    }
    It 'draws exactly what Teams, Slack and email get, for every alert, with and without details, and with groups left out' -Skip:(-not $node) {
        # Every piece of text in a drawing, in order. A bold word and what is behind it are one piece.
        $code = "const texts = x => typeof x !== 'object' ? [String(x)] : x.k.some(y => typeof y !== 'object') ? [x.k.map(y => texts(y).join('')).join('')] : x.k.flatMap(texts), draw = x => texts(x).map(s => s.replaceAll('\u00a0', ' ').trim()).filter(Boolean);
            const all = $sampleText, out = []; for (const t in all) for (const details of [true, false]) for (const hide of [[], ['timing', 'applications'], ['$($hideNames -join "','")']]) { const m = shown(all[t], { details, hide }); out.push({ t, details, hide, teams: draw(drawTeams(m, ['alex.kim@contoso.example'])), slack: draw(drawSlack(m)), email: draw(drawMail(m)) }); } return out"
        $drawn = Invoke-Rule $code | ConvertFrom-Json; Assert-Equal @($drawn).Count 60
        foreach ($d in $drawn) {
            $m = ConvertTo-Message $sample.($d.t).$(if ($d.details) { 'full' } else { 'plain' }) $d.hide; $about = "$($d.t), details $($d.details), without $($d.hide)"
            $said = [Collections.Generic.List[string]]::new()
            $walk = { param($Node) foreach ($n in @($Node)) { if ($n.text) { $said.Add(($n.text -replace '^\*\*(.+?:)\*\* ', '$1 ' -replace '\\([\\*_\[\]~`#<>])', '$1' -replace '</?at>', '')) }; if ($n.items) { & $walk $n.items }; if ($n.columns) { & $walk $n.columns } } }
            $card = (ConvertTo-TdTeamsBody $m 'alex.kim@contoso.example' | ConvertTo-Json -Depth 20 | ConvertFrom-Json -DateKind String).attachments[0].content; & $walk $card.body; foreach ($a in $card.actions) { $said.Add($a.title) }
            Assert-Equal ($d.teams -join "`n") ($said -join "`n") "Teams: $about"
            $slack = foreach ($b in (ConvertTo-TdSlackBody $m | ConvertTo-Json -Depth 20 | ConvertFrom-Json -DateKind String).blocks) {
                if ($b.type -eq 'section' -and $b.text.type -eq 'mrkdwn' -and $b.text.text -match '^<https') { [regex]::Matches($b.text.text, '\|([^|>]+)>') | ForEach-Object { $_.Groups[1].Value }; continue }
                if ($b.text) { $(if ($b.text.type -eq 'mrkdwn') { $b.text.text.Trim('*') } else { $b.text.text }) -split "`n" }; foreach ($f in $b.fields) { $f.text -split "`n" }
            }
            Assert-Equal ($d.slack -join "`n") ($slack -join "`n") "Slack: $about"
            $mail = (ConvertTo-TdEmailBody $m 'it@contoso.example').message.body.content -replace '<b>([^<>]+:)</b> ', '$1 '; $mail = [regex]::Matches($mail, '>([^<>]+)<') | ForEach-Object { [Net.WebUtility]::HtmlDecode($_.Groups[1].Value).Trim() } | Where-Object { $_ }
            Assert-Equal ($d.email -join "`n") ($mail -join "`n") "Email: $about"
        }
    }
    It 'draws an alert with plain parts only, whatever the server sends' -Skip:(-not $node) {
        $code = "const bad = '<img src=x onerror=a()>', m = { Title: bad, Body: bad, Lines: [bad, 0], Groups: [{ Title: bad, Key: 'x', Rows: { [bad]: bad } }], Log: [bad], Note: bad, Links: { [bad]: 'javascript:a()' }, Tone: 'good' }, tags = new Set(), walk = x => { if (typeof x === 'object') { tags.add(x.t); if (Object.keys(x).some(k => !['t', 'c', 'k'].includes(k))) tags.add('more'); x.k.forEach(walk); } }; [drawTeams(m), drawSlack(m), drawMail(m)].forEach(walk); return [...tags].filter(t => !['div', 'span', 'b'].includes(t))"
        Assert-Equal (Invoke-Rule $code) '[]'
    }
    It 'has the link only in its box and in the request that saves it' -Skip:(-not $node) {
        Assert-True $alertCode 'the part for alerts is not where the test looks'
        # The real code of the tab, with a pretend box, server and screen around it.
        $code = @'
const LINK = 'https://made-up.logic.azure.com/workflows/SECRET', said = [], sent = []; let answer, tab = 'alerts', busy = '', hook = null, shut = false;
let alerts = null, alertsBad = null, alertsAsked = 0, E = null, E0 = null, pickEach = false, linkGone = false, news = {}, refusedPlace = [], alertType = 'completed', alertAs = 'teams', list = [{ id: 'other', name: 'Other', kind: 'teams', types: ['failed'] }];
const $ = () => null, say = t => said.push(t), halt = (...t) => said.push(t.join(' ')), trouble = async (e, w) => said.push(w + JSON.stringify(e));
const form = () => { if (E && tab === 'alerts') hook ||= { value: '' }; }, show = form;
const ask = async (path, body) => { sent.push([path, JSON.stringify(body || '').includes('SECRET')]); const a = body ? answer : { places: list, etag: '2' }; if (a.why) throw a; return a; };
//CODE
const seen = () => JSON.stringify([said, alerts, E, E0, news, refusedPlace, alertsBad]).includes('SECRET'), out = [], now = name => out.push([name, hook?.value ? 'box' : 'empty', seen() ? 'LEAK' : 'clean', E ? 'open' : 'closed'].join(' '));
const begin = () => { takeAlerts({ places: [], etag: '1' }); openPlace(newPlace()); form(); E.name = 'A'; hook.value = LINK; };
(async () => {
  begin(); answer = { why: 'problems', problems: ['No: ' + LINK] }; await savePlace(); now('problems');
  answer = { why: 'down', problems: [], message: LINK }; await savePlace(); now('down');
  answer = { why: 'newer' }; await savePlace(); now('newer'); out.push(E.name + ' ' + alerts.etag + ' ' + unsaved());
  hook.value = LINK; answer = { places: [{ id: 'a', name: 'A', kind: 'teams', types: ['failed'] }], etag: '3', id: 'a' }; await savePlace(); now('saved'); out.push(news.a);
  begin(); now('again'); const old = hook; leaveAlerts(); out.push('left ' + (old.value || 'empty') + ' ' + E.name + ' ' + linkGone); now('left');
  begin(); const b = hook; closePlace(); form(); out.push('cancelled ' + (b.value || 'empty')); now('cancelled');
  openPlace(newPlace()); form(); leaveAlerts(); out.push('untouched ' + (E ? 'open' : 'closed'));
  begin(); answer = { why: 'offline' }; await savePlace(); now('no answer'); list = [...list, { ...toPlace(E), id: 'new' }]; answer = { why: 'newer' }; await savePlace(); now('saved the first time'); out.push(news.new);
  begin(); answer = { why: 'out' }; await savePlace(); now('signed out');
  out.push(sent.filter(s => s[1]).every(s => s[0] === 'builder/alerts') + ' ' + sent.filter(s => s[1]).length);
  console.log(out.join('\n'));
})();
'@
        $part = $alertCode -replace 'const focusOn = [^\n]+', 'const focusOn = () => {};'
        $got = "$rules`n$($code.Replace('//CODE', "$part`nconst focusOn = () => {};"))" | & $node - 2>&1; Assert-Equal $LASTEXITCODE 0 "$got"
        $want = 'problems box clean open', 'down box clean open', 'newer empty clean open', 'A 2 true', 'saved empty clean closed', 'saved', 'again box clean open', 'left empty A true', 'left empty clean open', 'cancelled empty', 'cancelled empty clean closed', 'untouched closed', 'no answer box clean open', 'saved the first time empty clean closed', 'saved', 'signed out empty clean open', 'true 7'
        Assert-Equal ($got -join ' | ') ($want -join ' | ')
    }
    It 'has the box for the link hidden, and never writes it down' {
        $make = [regex]::Match($page, '(?s)function makeHook\(\) \{.*?\n\}').Value; Assert-True ($make -match "autocomplete: 'off'" -and $make -match "type: dots \? 'text' : 'password'" -and $make -match "dots \? ' masked'")
        Assert-True ($page -match '\.masked\{-webkit-text-security:disc\}'); Assert-True ($page -notmatch 'console\.'); Assert-True ($page -match "'pagehide', \(\) => \{[^\n]*noLink\(\)")
        Assert-Equal ([regex]::Matches($page, 'localStorage\.setItem').Count) 1; Assert-Equal ([regex]::Matches($page, 'sessionStorage\.setItem\(([^;]*)\);')[0].Groups[1].Value) 'STORE, mineKey'
    }
}

Describe 'Configurator: see-through window' {
    It 'writes only off, and never on' -Skip:(-not $node) {
        $code = "const a = 'glass' in S.brand; put(S, live, 'brand.glass', false); const b = S.brand.glass, said = changes(S, live); put(S, live, 'brand.glass', true); return [a, b, said, 'glass' in S.brand, 'glass' in noTrue({ brand: { glass: true } }).brand, noTrue({ brand: { glass: false } }).brand.glass]"
        Assert-Equal (Invoke-Rule $code $builtIn) '[false,false,[["See-through window","on \u2192 off"]],false,false,false]'
        foreach ($m in 'live = noTrue(d.checklist)', 'older(noTrue(d.checklist), live)', 'noTrue(merge(k.base, k.mine, S))') { Assert-True ($page.Contains($m)) $m }
    }
}

Describe 'Configurator: invitations' {
    It 'shows them, and sends renew only when the role is set again' {
        foreach ($m in 'Invited, waiting for the first sign-in', 'The invitation ran out. Set the role again.', "if (p.expired && v === 'admin') p.renew = true; else delete p.renew;", 'has 7 days to sign in') { Assert-True ($page.Contains($m)) $m }
        Assert-Equal ([regex]::Matches($page, 'renew = true').Count) 1
    }
}

Describe 'Configurator: changes that wait in the browser' {
    It 'keeps those of every tab, and offers what a closed one left' -Skip:(-not $node) {
        $code = @'
const box = () => { const o = {}; for (const [k, f] of Object.entries({ getItem: k => k in o ? o[k] : null, setItem: (k, v) => { o[k] = String(v); }, removeItem: k => { delete o[k]; } })) Object.defineProperty(o, k, { value: f, configurable: true }); return o; };
const localStorage = box(), locks = new Set(), out = [], DRAFTS = process.env.TD_DRAFTS;
const list = title => ({ brand: { title }, timing: {}, items: [] }), wait = () => new Promise(r => setTimeout(r, 5));
// One tab: the real code, with its own window storage and the locks of the browser.
function open(online, sessionStorage = box()) {
  let mine = ''; const navigator = { locks: { request: async k => { mine = k; locks.add(k); }, query: async () => ({ held: [...locks].map(name => ({ name })) }) } };
  const t = new Function('localStorage', 'sessionStorage', 'navigator', 'copy', 'same', 'merge', 'isBox', 'noTrue', 'online', `let S = copy(online), live = copy(online), etag = '1', past = [], keepT = 0, noStore = false; const said = [], halt = (...x) => said.push(x[1]), say = x => said.push(x), change = (p, f) => f(S);
    ${DRAFTS}
    holdLock(); return { set: v => { S.brand.title = v; keep(); }, start: useOlds, title: () => S.brand.title, olds: () => olds, take: takeOld, publish: () => { live = copy(S); keep(); }, said, key: () => mineKey, bad: () => { S.brand.title = 'x'; keep(); return noStore; } };`)(localStorage, sessionStorage, navigator, copy, same, merge, isBox, noTrue, online);
  return { ...t, session: sessionStorage, close: () => locks.delete(mine) };
}
(async () => {
  const a = open(list('Live')), b = open(list('Live')); await wait(); a.set('A'); b.set('B'); out.push(Object.keys(localStorage).length);
  const c = open(list('Live')); await c.start(); out.push(c.olds().length + ' ' + c.title()); b.publish(); out.push(Object.values(localStorage).filter(x => x.includes('"A"')).length + ' ' + Object.keys(localStorage).length);
  a.close(); const d = open(list('Live')); await d.start(); out.push(d.olds().length + ' ' + d.title()); d.take(d.olds()[0]); out.push(d.title() + ' ' + Object.keys(localStorage).length + ' ' + localStorage.getItem(d.key()).includes('"A"'));
  d.close(); const e = open(list('Live'), d.session); await e.start(); out.push(e.title() + ' ' + e.said.join());
  e.close(); const f = open(list('A')); await f.start(); out.push(f.olds().length + ' ' + Object.keys(localStorage).length);
  localStorage.setItem('touchdown-builder', JSON.stringify({ at: new Date().toISOString(), etag: '0', base: list('Old'), mine: list('Mine') })); localStorage.setItem('touchdown-builder.x', '{'); localStorage.setItem('touchdown-builder.y', JSON.stringify({ at: '2020-01-01T00:00:00Z', etag: '0', base: list('Old'), mine: list('Mine') })); localStorage.setItem('other', '1');
  const g = open(list('Live')); await g.start(); out.push(g.olds().map(x => x.key).join() + ' ' + Object.keys(localStorage).sort().join());
  Object.defineProperty(localStorage, 'setItem', { value: () => { throw new Error('full'); } }); out.push(g.bad() + ' ' + g.said.join());
  console.log(out.join('\n'));
})();
'@
        $env:TD_DRAFTS = Get-Part 'drafts'; try { $got = "$rules`n$code" | & $node - 2>&1; Assert-Equal $LASTEXITCODE 0 "$got" } finally { Remove-Item Env:TD_DRAFTS }
        $want = '2', '0 Live', '1 1', '1 Live', 'A 1 true', 'A Your changes from before are still here.', '0 0', 'touchdown-builder other,touchdown-builder', 'true This browser cannot keep your changes'
        Assert-Equal ($got -join ' | ') ($want -join ' | ')
    }
    It 'asks before the page closes, and only listens when there is something to lose' {
        Assert-True ($page -match "function guard\(\) \{ if \(!shut && \(\(S && !same\(S, live\)\) \|\| unsavedPeople\(\) \|\| unsaved\(\)\)\) addEventListener\('beforeunload', stay\); else removeEventListener"); Assert-Equal ([regex]::Matches($page, "addEventListener\('beforeunload'").Count) 1
    }
}

Describe 'Configurator: the server' {
    It 'never waits longer than a minute, and says what is sure and what is not' -Skip:(-not $node) {
        $code = @'
let seconds = 0, kind = 'offline', data = null, noStore = false; class Problem extends Error { constructor() { super('x'); this.kind = kind; this.data = data; } } const td = { Problem, ask: async (u, o) => { seconds = o.seconds; throw new Problem(); } };
//CODE
(async () => {
  const out = []; for (const k of ['offline', 'signedout', 'denied', 'missing', 'conflict', 'refused', 'limit', 'down']) { kind = k; data = k === 'refused' ? { problems: ['No', 5] } : null; await ask('builder/publish', {}).catch(e => out.push(e.why + (e.problems.length ? ' ' + e.problems : ''))); }
  const words = (why, what, still) => wordsFor({ why, message: '' }, what, still).join(' '); console.log([seconds, out.join(), words('offline', 'publish'), words('offline', 'place'), words('role', 'publish', false), words('out', 'people')].join('\n'));
})();
'@
        $got = $code.Replace('//CODE', (Get-Part 'ask')) | & $node - 2>&1; Assert-Equal $LASTEXITCODE 0 "$got"
        Assert-Equal $got[0] '60'; Assert-Equal $got[1] 'offline,out,role,none,newer,problems No,5,wait,down'
        Assert-True ($got[2] -match 'longer than a minute, so it may be published already\. Your changes are kept in this browser\..*nothing happens twice'); Assert-True ($got[3] -match 'except the link')
        Assert-True ($got[4] -match '^You are not a Touchdown admin anymore .*nothing was published.*Ask another admin to add you again under People\.$'); Assert-True ($got[5] -match '^Your sign-in has ended So nothing was saved\.')
        Assert-True ($page -notmatch '\bfetch\(') 'every call goes through the shared part, which has the time limit'
    }
    It 'shows why a strict policy rule was refused next to its own switch' -Skip:(-not $node) {
        $config = [IO.File]::ReadAllText("$root\Client\Touchdown.Config.ps1"); if ($config -match 'cannot be turned on here') { foreach ($n in 'They have to answer', 'Sign them out if they decline') { Assert-True ($config.Contains($n) -and $page.Contains("'$n'")) $n } }
        $line = [regex]::Match($page, '(?m)^const refusedAt = .*$').Value; $code = "let refused = ['(mustAnswer) cannot be turned on here.', 'Something else.'];`n$line`nconsole.log(JSON.stringify(['accept.mustAnswer', 'accept.signOutOnDecline', 'accept.text'].map(refusedAt)));"
        Assert-Equal ($code | & $node -) '["(mustAnswer) cannot be turned on here.","",""]'; Assert-True ($page.Contains('must be in the package first'))
    }
    It 'works before the first checklist, and shows why nothing can be published' { foreach ($m in 'first = !!d.first', 'No checklist is online yet', "cannot = d.canPublish === false ? d.message", 'const can = !p.length && !cannot && (first || c.length)'.Replace('const ', '')) { Assert-True ($page.Contains($m)) $m } }
    It 'loads people and alerts on their own, so one error does not close the page' { foreach ($m in "ask('builder/access')", "ask('builder/alerts')", 'waiting(peopleBad, loadPeople)', 'waiting(listBad, loadList)', 'loadList(); loadAlerts();') { Assert-True ($page.Contains($m)) $m } }
}

Describe 'Configurator: safety' {
    It 'loads nothing, and puts text from the server on the page only as text' {
        Assert-True ($page -notmatch '(?i)<script[^>]+src|<link|<img|<iframe|@import|https?://' -and $page -cnotmatch '[:\s]url\('); Assert-True ($page -notmatch '(?i)innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\(|new Function|DOMParser|srcdoc|createContextualFragment')
        foreach ($k in 'css', 'js') { Assert-Equal ([regex]::Matches($page, "/\*td-shared-$k\*/").Count) 1 $k }
    }
    It 'has an address for every section' { foreach ($k in 'look', 'words', 'apps', 'policy', 'timing', 'alerts', 'people', 'history') { Assert-True ($page.Contains("['$k', ")) $k }; Assert-True ($page.Contains("addEventListener('hashchange'")) }
    It 'has a script without mistakes' -Skip:(-not $node) { $f = "$TestDrive\page.js"; [IO.File]::WriteAllText($f, [regex]::Match($page, '(?s)<script>(.*)</script>').Groups[1].Value); $said = & $node --check $f 2>&1; Assert-Equal $LASTEXITCODE 0 "$said" }
}

# ---- the steps, a settings file, and that no setting is lost
$firstPart = Get-Part 'first'
$starter = [IO.File]::ReadAllText("$root\touchdown.starter.json")
function Invoke-First {
    <# What the page opens: the part, whether it shows the steps, the company name, and whether anything counts as changed. #>
    param([string]$Checklist, [bool]$First, [int]$Versions, [string]$Who = 'priya.shah@contoso.example', [string]$Hash = '')
    $code = @"
const isStep = t => ['look', 'apps', 'signins', 'policy', 'alerts', 'review'].includes(t), STEPS = [['look']], first = $("$First".ToLower()), versions = Array($Versions).fill({}), me = { name: '$Who' }, fromHash = () => '$Hash';
let steps = false, guessed = '', tab = fromHash() || 'all'; const before = copy(live); return ((live) => { let S; $firstPart
begin(); S = copy(live); const rest = o => JSON.stringify({ ...o, brand: { ...o.brand, company: 0 } }); return [tab, steps, live.brand.company, same(S, live), rest(live) === rest(before)]; })(live);
"@
    Invoke-Rule $code $Checklist
}
Describe 'Configurator: the first time' {
    It 'opens the steps only when nothing was ever published' -Skip:(-not $node) {
        Assert-Equal (Invoke-First $starter $true 0) '["look",true,"Contoso",true,true]'          # the guessed name is not a change yet, and nothing else is touched
        Assert-Equal (Invoke-First $fullText $false 2) "[`"all`",false,`"$($full.brand.company)`",true,true]"
        Assert-Equal (Invoke-First $starter $true 1) '["all",false,"Your company",true,true]'          # published before, and the newest one is gone: no steps, no guessing
        Assert-Equal (Invoke-First $starter $false 0) '["all",false,"Your company",true,true]'
    }
    It 'keeps the settings of a company that has them in the package already' -Skip:(-not $node) {
        $own = $fullText | ConvertFrom-Json; $own.brand.company = 'Fabrikam'
        Assert-Equal (Invoke-First ($own | ConvertTo-Json -Depth 20) $true 0) '["look",true,"Fabrikam",true,true]'
    }
    It 'goes to the part an old link asks for' -Skip:(-not $node) {
        Assert-Equal (Invoke-First $starter $true 0 -Hash 'people') '["people",false,"Contoso",true,true]'; Assert-Equal (Invoke-First $starter $true 0 -Hash 'policy') '["policy",true,"Contoso",true,true]'
        Assert-Equal (Invoke-First $fullText $false 2 -Hash 'policy') "[`"policy`",false,`"$($full.brand.company)`",true,true]"
    }
    It 'only guesses a name the address really says' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "return ['a@contoso.com', 'a@mail.contoso.co.uk', 'a@sub.contoso.example', '', null, 'priya', 'a@localhost', 'a@10.0.0.1'].map(companyFrom)") '["Contoso","Contoso","Contoso","","","","",""]'
        Assert-True ($page -match "if \(first && /\^\\s\*your company\\s\*\`$/i\.test\(S\.brand\.company\)\)") 'nobody may publish "Your company"'
    }
    It 'asks for a policy link, or leaves the policy out' { foreach ($m in 'choose Skip for now', 'if (offered && same(S.accept, offered)) delete S.accept', "if (from === 'policy' && t !== 'policy') noOffer()") { Assert-True ($page.Contains($m)) $m } }
}
Describe 'Configurator: links, removing a place, and taking the policy out' {
    It 'says where links may go, at every box for a link and before publishing' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "return [[], ['contoso.com'], ['contoso.com', 'contoso.sharepoint.com'], null].map(sitesSaid)") '["Links can go to any website. Your setup can limit this to your own sites.","Links can only go to contoso.com, and sites under it.","Links can only go to contoso.com, contoso.sharepoint.com, and sites under them.","Your setup decides which websites links can go to. Without a list of sites there, any website is allowed."]'
        foreach ($m in "text\('brand\.ticketUrl'", "text\('accept\.linkUrl'", "text\(p \+ 'fix\.open\.0'", "f3 = field\(", "id: 'sites' \}") { Assert-True ($page -match "$m[^`n]*?sitesSaid\(sites\)") $m }
        $t = [regex]::Match($page, '(?m)^function take\(d\).*').Value; $ask = { param($d) Invoke-Rule "let sites, etag, builtIn, first, cannot, versions, listBad; const f = new Function('noTrue', 'let sites, live, etag, builtIn, first, cannot, versions, listBad; ' + $($t | ConvertTo-Json -Compress) + '; return d => { take(d); return sites; }')(x => x); return f($d) ?? 'unknown'" }
        Assert-Equal (& $ask "{ checklist: {}, linkSites: ['contoso.com'] }") '["contoso.com"]'; Assert-Equal (& $ask '{ checklist: {}, linkSites: [] }') '[]'; Assert-Equal (& $ask '{ checklist: {} }') '"unknown"'
        Assert-Equal (& $ask "{ checklist: { linkSites: ['contoso.com'] }, builtIn: true }") '["contoso.com"]'; Assert-Equal (& $ask '{ checklist: {}, builtIn: true, canPublish: false }') '"unknown"'
    }
    It 'always says to delete the webhook too when a place is removed' {
        foreach ($k in 'Teams', 'Slack', 'Teams or Slack') { Assert-True ($page -match "Also delete the webhook in $k, because the old link keeps working there") $k }; Assert-Equal ([regex]::Matches($page, '\bremovePlace\(p\.id\)').Count) 1; Assert-True ($page -match 'if \(await td\.confirm\([^\n]*REMOVE\[p\.kind\][^\n]*removePlace\(p\.id\)')
        Assert-True ([IO.File]::ReadAllText("$root\Azure\Set-TouchdownWebhook.ps1").Contains('also delete the webhook there, because the old link keeps working'))
    }
    It 'asks once more before the policy goes away for everybody, and only then' -Skip:(-not $node) {
        $f = [regex]::Match($page, '(?s)async function sendIt\(\) \{.*?\n\}').Value; Assert-True ($page -match "act\('publish',[^\n]*?, sendIt, \{"); Assert-Equal ([regex]::Matches($page, '(?<!function )\bpublish\(\)').Count) 1 'nothing else publishes'
        $js = "$f`nlet live, S, yes, asked, sent; const td = { confirm: async () => { asked++; return yes; } }, publish = () => { sent++; }; (async () => { const out = []; for (const [a, b, y] of [[1, 0, 0], [1, 0, 1], [1, 1, 0], [0, 0, 0], [0, 1, 0]]) { live = a ? { accept: {} } : {}; S = b ? { accept: {} } : {}; yes = !!y; asked = sent = 0; await sendIt(); out.push([asked, sent].join('')); } console.log(out.join()); })();"
        Assert-Equal "$($js | & $node - 2>&1)" '10,11,01,01,01'
    }
}
Describe 'Configurator: a settings file' {
    New-Root
    It 'reads back exactly what it downloaded, and keeps settings it does not know' -Skip:(-not $node) {
        foreach ($c in $builtIn, $fullText, $futureText) { Assert-Equal (Invoke-Rule 'const r = fromFile(JSON.stringify(S, null, 2) + "\n", live), o = copy(live); delete o.linkSites; return [!!r.list, JSON.stringify(r.list) === JSON.stringify(o)]' $c) '[true,true]' }
    }
    It 'keeps the relay address and version of now, and computers accept the result' -Skip:(-not $node) {
        $r = Invoke-Rule "S.relayUrl = 'https://other.contoso.example'; S.version = '0.0.1'; S.linkSites = ['other.contoso.example']; S.brand.title = 'New'; const r = fromFile('\ufeff' + JSON.stringify(S), live).list; return { list: r, kept: r.relayUrl === live.relayUrl && r.version === live.version && !('linkSites' in r), what: changes(r, { ...live, linkSites: undefined }).map(c => c[0]) }" | ConvertFrom-Json
        Assert-True $r.kept; Assert-Equal ($r.what -join '|') 'Heading while installing'; Test-Made ($r.list | ConvertTo-Json -Depth 20)
    }
    It 'refuses everything else without taking a part of it' -Skip:(-not $node) {
        $r = Invoke-Rule "const not = f => { const o = copy(live); f(o); return JSON.stringify(o); }; return ['', 'x', 'null', '[]', '{}', '{`"brand`":{}}', not(o => { o.items = {}; }), not(o => { o.items[1].id = o.items[0].id; }), not(o => { o.items[0].check = 'app'; }), not(o => { o.items[0].name = { a: 1 }; }), not(o => { o.brand.title = 5; }), not(o => { o.accept = []; }), not(o => { o.words = { accept: {} }; }), not(o => { delete o.timing; }), ' '.repeat(5 * MOST.checklist)].map(t => { const r = fromFile(t, live); return !r.list && r.bad.length > 10; })" | ConvertFrom-Json
        Assert-Equal @($r).Count 15; Assert-Equal @($r | Where-Object { -not $_ }).Count 0
    }
    It 'only loads it here. Nothing is sent, and nothing is published' {
        $f = [regex]::Match($page, '(?s)async function importing\(\) \{.*?\n\}').Value; Assert-True ($f.Contains('differences(r.list, S)') -and $f.Contains("goTo('review')")); Assert-True ($f -notmatch '\bask\(|publish\(|savePlace|savePeople') 'the file is never sent by this'
        Assert-Equal ([regex]::Matches($page, "ask\('builder/publish'").Count) 1
    }
    It 'has no links and no people in the download' { $f = [regex]::Match($page, '(?s)function download\(\) \{.*?\n').Value; Assert-True ($f.Contains('JSON.stringify(S, null, 2)')); Assert-True ($f -notmatch 'alerts\.|hook|liveA|\bA\b') }
    It 'reads a text file with a policy, and nothing that is not text' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "const b = (...x) => new Uint8Array(x).buffer; return [fileText(b(0xef, 0xbb, 0xbf, 65, 0xc3, 0xa9)), fileText(b(0xff, 0xfe, 65, 0, 0xe9, 0)), fileText(b(0xfe, 0xff, 0, 65)), fileText(b(65, 0xe9)), fileText(b(37, 80, 0, 1)), fileText(b())]") '["A\u00e9","A\u00e9","A","A\u00e9",null,""]'
        Assert-True ($page.Contains("accept: '.txt,text/plain'")); Assert-True ($page -notmatch '\.docx|\.pdf|application/pdf') 'PDF and Word are not offered'
    }
}
Describe 'Configurator: nothing is lost' {
    It 'still has a box for every setting the page before it could change' {
        foreach ($p in 'brand.company', 'brand.title', 'brand.subtitle', 'brand.support', 'brand.ticketUrl', 'brand.doneTitle', 'brand.doneText', 'brand.stuckTitle', 'brand.stuckText', 'accept.title', 'accept.text', 'accept.linkUrl', 'accept.linkLabel') { Assert-True ($page.Contains("text('$p'")) $p }
        foreach ($p in 'accept.declineReasonMin', 'timing.overdueMinutes', 'timing.openAnywayMinutes', 'timing.openDelaySeconds', 'timing.checkSeconds', 'timing.giveUpHours') { Assert-True ($page.Contains("number('$p'")) $p }
        foreach ($p in 'brand.theme', 'brand.glass', 'runFor', 'timing.waitForProcess', 'accept.allowDecline') { Assert-True ($page.Contains("set('$p'")) $p }
        foreach ($p in 'accept.mustAnswer', 'accept.signOutOnDecline') { Assert-True ($page.Contains("tick('$p'")) $p }
        foreach ($p in 'logo', 'logoDark', 'icon') { Assert-True ($page.Contains("picture('$p'")) $p }
        foreach ($p in "text(p + 'name'", "text(p + 'help'", "text(p + 'fix.label'", "text(p + 'fix.open.0'", "text(p + 'check.name'", "text(p + 'slowNote'", "number(p + 'timeoutMinutes'", "number(p + 'slowAfterMinutes'", "tick(p + 'required'", 'check.backup`', "change('brand.accent'", "text('words.' + k") { Assert-True ($page.Contains($p)) $p }
        Assert-Equal ([regex]::Matches($page, 'WORDS\.map\(\(\[g, l\]').Count) 1          # every word the window knows, and the list itself is compared with the window above
    }
    It 'still does everything else: undo, discard, history, people, alerts, the checklist itself' {
        foreach ($p in 'past.pop()', "'Discard all changes'", 'useVersion(v)', "'builder/access'", "'builder/alerts/test'", "'builder/alerts/remove'", "'Keep the old link'", "'Show the checklist this page makes'", "'See their changes'", "'Keep mine'", 'Update Touchdown on your computers first', 'Both must be in the package first', "'Move up'", "'Move down'", "'ArrowUp'", 'setPointerCapture') { Assert-True ($page.Contains($p)) $p }
    }
    It 'moves apps among the apps, and leaves the sign-ins where they are' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "const l = 'aXbcY'.split('').map(id => ({ id })); return [reorder(l, ['c', 'a', 'b']), reorder(l, ['Y', 'X']), reorder(l, ['a', 'b', 'c'])].map(x => x.map(i => i.id).join(''))") '["cXabY","aYbcX","aXbcY"]'
    }
    It 'knows the part of every setting it has a box for, so each change has a way back to it' -Skip:(-not $node) {
        Assert-Equal (Invoke-Rule "return Object.keys(NAMES).filter(k => /^(brand|accept|timing)\.|^runFor$/.test(k) && !partOf(k))") '[]'
        Assert-Equal (Invoke-Rule "S.brand.company = 'A'; S.items[0].name = 'B'; S.items.pop(); S.timing.overdueMinutes = 5; delete S.accept; const d = differences(S, live); return [d.every(x => x.part && x.what && x.was && x.now), d.length === changes(S, live).length]") '[true,true]'
    }
    It 'calls itself the Configurator everywhere' {
        Assert-True ($page.Contains('<title>Configurator - Touchdown</title>')); Assert-True ($page -match '<h1[^>]*>Configurator</h1>'); Assert-True ($page -notmatch 'Settings page|>Settings<')
        Assert-True ([IO.File]::ReadAllText("$root\LiveView\Shared\td.js").Contains("['settings', 'Configurator', 'builder']"))
    }
}
