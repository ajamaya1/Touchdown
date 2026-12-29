# Notes for Claude

## How to work with the owner
- Plain words, no jargon. Short replies.
- Slow and conversational: one small thing per message, then wait for their answer.
- Make small choices yourself and say what you picked in one line. Only ask for things only they know (addresses, tenant details, which apps).
- They talk by voice dictation, so messages may have typos.

## What Touchdown is
A checklist window that opens after Autopilot when the person reaches the desktop. It checks apps (Company Portal, OneDrive, Microsoft 365, Teams, and so on), reports to an Azure relay with the Intune device certificate (no secrets on the device), and sends Teams/Slack messages from Azure. See README.md and TASKS.md.

## Order of work
User experience (mostly done) -> testing in Hyper-V -> security -> Azure (notifications and logging).
Production uses classic Autopilot with group tags. Testing happens in the test tenant only.

## Where things stand
- Version 1.1.7 is built, not yet tried on a machine.
- Window: one page with every step in view (the person's steps, then apps, then the policy), sized to the checklist and screen, person and computer details on the side, and a failure screen ("Some apps didn't finish", Open a ticket). A red row says why an app failed when Intune's logs say so. Microsoft 365 gets 2 hours, with a calm note after 30 minutes.
- Policy: a step in the window, typed or behind a link. Accept, or Decline with an optional reason. `signOutOnDecline` signs the person out by force. Each answer becomes a printable record in the records storage account.
- OneDrive step: green only when signed in, folders backed up (`backup` on the check) and syncing. Not yet proven with a real work account.
- Checklist: can be changed online with `Azure\Set-TouchdownChecklist.ps1`. The built-in copy limits what an online one may do.
- Alerts: Teams, Slack or email, set up with `Azure\Add-TouchdownAlerts.ps1`. Instant updates on the live page (SignalR) are optional and off by default.
- Only runs on brand-new computers (newDevicesOnly). Must be a required app that ESP waits for.
- Placeholders still in touchdown.json: relayUrl, brand.ticketUrl, accept.linkUrl.
- Tests: `pwsh -File .\Tests\Run-Tests.ps1` (needs PowerShell 7). Demo: `powershell -STA -File .\Dev\Show-Window.ps1` (add `-Stage stuck`, `-Stage policy` or `-Stage done`).
- Never run for real: the installer, Intune upload, Azure, real Autopilot.
- How it works: Docs\ARCHITECTURE.md. For IT Security: Docs\SECURITY-ARCHITECTURE.md. Update both with every change to the code.

## Next step
Try 1.1.7 in Hyper-V on this machine. The owner's account needs to be in the Hyper-V Administrators group (they run that as admin themselves). Watch test machines by taking screenshots of the VM screen from the host and reading `C:\ProgramData\Touchdown\Logs\touchdown-audit.jsonl` inside the VM with PowerShell Direct. The owner may sign in to Lokka so you can reach their test tenant: stay in the test tenant and ask before changing anything there.
