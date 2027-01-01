# Notes for Claude

## How to work with the owner
- Plain words, no jargon. Short replies.
- Slow and conversational: one small thing per message, then wait for their answer.
- Make small choices yourself and say what you picked in one line. Only ask for things only they know (addresses, tenant details, which apps).
- They talk by voice dictation, so messages may have typos.

## What Touchdown is
A checklist window that opens after Autopilot when the person reaches the desktop. It checks apps (Company Portal, OneDrive, Microsoft 365 Apps, Teams, and so on), reports to an Azure relay with the Intune device certificate (no secrets on the computer), and sends alerts to Teams, Slack or email from Azure. IT has four pages: Live, Metrics, Configurator and Wall display. See README.md and TASKS.md.

## Order of work
User experience (mostly done) -> testing in Hyper-V -> security -> Azure (notifications and logging).
Production uses classic Autopilot with group tags. Testing happens in the test tenant only.

## Where things stand
- Version 1.3.1 is built, tested with made-up data, and in the test tenant since 1 January 2027: the script in Intune and the relay. The pages have the glass look, and Live is a list of rows that open (no cards: the owner does not want boxes).
- **Not proven yet:** a real Azure run of the new deployment and Setup, the see-through window on a real laptop, and OneDrive with a real work account. The full list is in TASKS.md.
- Setup: `Setup.cmd` (or `Start-TouchdownSetup.ps1`) builds, updates, checks and removes everything with one sign-in. It never puts the script in Intune and never assigns it.
- Window: one page with every step in view (the person's steps, then apps, then the policy). On Windows 11 the wallpaper shows through softly (`brand.glass`). A red row says why an app failed when Intune's logs say so.
- Policy: typed or behind a link. Accept, or decline with a reason. `touchdown.json` ships with `mustAnswer` and `signOutOnDecline` both on (the owner asked for it). `touchdown.starter.json`, which Setup uses, has no policy. An online checklist can turn either on only when the built-in one has it on.
- Checklist: changed online in the Configurator, or with `Azure\Set-TouchdownChecklist.ps1`. The built-in copy limits what an online one may do. `linkSites` is never put online.
- Alerts: nine kinds, plus the daily summary. Teams and Slack only through a pasted link. Set up in Setup, the Configurator or with `Azure\Add-TouchdownAlerts.ps1`. Instant updates on Live (SignalR) are optional and off by default.
- Lines that start with "Touchdown had a problem with" or "Touchdown stopped by surprise" are about Touchdown itself, never a failed app.
- The build takes the comments out of Touchdown's own scripts before signing, because of Intune's 200 KB limit. The full scripts are in `Client`.
- Only works on brand-new computers (`newDevicesOnly`). As a Windows app it must be required, and the Enrollment Status Page must wait for it.
- Example addresses still in touchdown.json: relayUrl, brand.ticketUrl, accept.linkUrl. The build stops while they are there.
- The look and the words of all pages have one source: `LiveView\Shared` (see its README). Words: setup, computer, person, site, group tag, alert place, daily summary, publish.
- Tests: `pwsh -File .\Tests\Run-Tests.ps1` (needs PowerShell 7 and Node). Window: `powershell -STA -File .\Dev\Show-Window.ps1` (add `-Stage stuck`, `-Stage policy` or `-Stage done`). Pages: `node Dev\Start-DevBuilder.mjs`, then http://127.0.0.1:8797/cases.
- How it works: Docs\ARCHITECTURE.md. For IT security: Docs\SECURITY-ARCHITECTURE.md. Update both with every change to the code.
- This repository is public: no tenant names or IDs, no real names, addresses or computer names. Use contoso.example.

## Next step
Test 1.3.1 in full rounds on the real test laptop (pre-provisioning, Reseal, then the person signs in). The owner asked for the laptop only: the test VMs are off, not deleted. Ask the owner before anything changes in Azure, Intune or Teams, and stay in the test tenant. The owner's account needs to be in the Hyper-V Administrators group (they run that as admin themselves). Watch test machines by taking screenshots of the VM screen from the host and reading `C:\ProgramData\Touchdown\Logs\touchdown-audit.jsonl` inside the VM with PowerShell Direct. The owner may sign in to Lokka so you can reach their test tenant.
