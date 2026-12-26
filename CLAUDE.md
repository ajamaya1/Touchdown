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
- Window: side panel with person and computer details, failure screen ("Some apps didn't finish", Open a ticket), Microsoft 365 gets 2 hours with a calm note after 30 minutes, policy box that only turns on after the policy link is opened. Agreeing is logged on the device and sent as a "Policy accepted" message.
- Only runs on brand-new computers (newDevicesOnly). Must be a required app that ESP waits for.
- Placeholders still in touchdown.json: relayUrl, brand.ticketUrl, accept.linkUrl.
- Tests: `pwsh -File .\Tests\Run-Tests.ps1` (needs PowerShell 7). Demo: `powershell -STA -File .\Dev\Show-Window.ps1` (add `-Stage stuck` or `-Stage done`).
- Never run for real: the installer, Intune upload, Azure, real Autopilot.

## Next step
Test in Hyper-V on this machine. The owner's account needs to be in the Hyper-V Administrators group (they run that as admin themselves). Watch test machines by taking screenshots of the VM screen from the host and reading `C:\ProgramData\Touchdown\Logs\touchdown-audit.jsonl` inside the VM with PowerShell Direct. The owner may sign in to Lokka so you can reach their test tenant: stay in the test tenant and ask before changing anything there.
