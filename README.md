# Touchdown

When someone gets a new laptop and reaches the desktop, a small window shows what is left to do. Items turn green as they finish. A company policy can be one of the steps. IT sees every setup live and keeps a searchable history in Azure. Teams, Slack or email gets a message when a setup starts (during Autopilot), finishes (the person is done and closes the window), takes too long or fails, and when the policy is answered.

How it works in detail is in [Docs\ARCHITECTURE.md](Docs/ARCHITECTURE.md). For an IT Security review, see [Docs\SECURITY-ARCHITECTURE.md](Docs/SECURITY-ARCHITECTURE.md).

## How the pieces fit

1. **The window** runs as the person. It checks the items in `touchdown.json` every 5 seconds.
2. **The sender** runs in the background as SYSTEM. It writes the audit log and sends news to the relay within about 3 seconds. If the laptop is offline it saves everything and tries again.
3. **The relay** runs in your Azure. It only accepts laptops with a certificate from Intune that are also in *your* Intune. It updates the live view, the history and the channels, and saves a record of each policy answer.
4. **The live view** is a web page that refreshes every 3 seconds. Only people you add can open it. A viewer sees how setups are going. An admin can also open policy records and change Touchdown there. It can also change instantly, which is off by default: see `Docs\Instant-Updates.md`.

No webhook address or password is ever on a laptop.

## See the window

This plays a whole setup with pretend progress. Nothing is checked or sent.

```powershell
powershell -STA -ExecutionPolicy Bypass -File .\Dev\Show-Window.ps1
```

Add `-Stage attention`, `-Stage policy` or `-Stage done` to hold one moment, and `-Theme Dark` for dark mode. Pictures are in `Docs`.

- **Words and color** are in the `brand` part of `touchdown.json`.
- **Logo:** save it as `Client\logo.png`. It replaces the company name at the top. Or put it in the checklist as `brand.logo`, with `brand.logoDark` for dark mode. The one in the checklist wins.
- **Taskbar icon:** save a square picture as `Client\icon.png`, 64 by 64 or so, or use `brand.icon` in the checklist. Without it, people see a check mark in your brand color.
- **Light or dark:** `brand.theme` can be `auto`, `light` or `dark`.
- **Your own words:** change headings, buttons and row words with `words` in the checklist. The [list of settings](Docs/ARCHITECTURE.md#44-the-window) says what each one does.
- **Where an item shows up:** items with a `fix` button go under "For you to do". The rest go under "Installing on its own". The policy comes last. The window sizes itself to the number of apps.
- **OneDrive:** `"check": { "type": "onedrive", "backup": true }` waits until the person is signed in, Desktop, Documents and Pictures are backed up, and it is syncing. Leave out `backup` if you don't use folder backup.

## Try it on this PC (no Azure needed)

```powershell
pwsh -File .\Dev\Start-DevRelay.ps1
```

Open http://localhost:8787/board, then look at "Pretend run" at the bottom of this page.

## What you need first

- **PowerShell 7.5 or newer.** Open it with `pwsh`. The PowerShell that comes with Windows is too old for these scripts.
- **Two modules:** `Install-Module Az.Accounts, Microsoft.Graph.Authentication -Scope CurrentUser`. Email alerts also need Microsoft's Exchange module, and the script offers to install it. The lab needs Hyper-V turned on.
- **Unblock the ZIP.** If you downloaded this as a ZIP, run `Unblock-File .\<name>.zip` before you unpack it. Otherwise Windows may refuse to run the scripts.
- **A normal Microsoft cloud.** The government and China clouds do not work.

## Set up your test tenant

Do these in order.

1. **Save the Intune certificates.** On any laptop already enrolled in Intune, run `Azure\Export-IntuneCa.ps1`. Copy `intune-ca.pem` here. It holds nothing secret.
2. **Build the Azure side.** Use one account for both sign-ins. In Azure it needs Owner on the subscription, or only Owner on the resource group if that exists and the Azure services are switched on already. In Entra it needs Privileged Role Administrator and Cloud Application Administrator. Global Administrator has both.
   ```powershell
   .\Azure\Deploy-TouchdownRelay.ps1 -TenantId <test tenant> -SubscriptionId <id> -IntuneCaPath .\intune-ca.pem
   ```
   **Where the data is kept:** without `-Location` everything goes to `southcentralus`, which is in Texas. For another place add it, like `-Location westeurope`. Choose before the first run, because Azure cannot move it later. After that you can leave it out: the script finds the region by itself, and stops if you give another one.

   It prints the relay address, the live view address, the Key Vault name and the name of the records account (**Records**). You need that last one to put the checklist online.

   You become the first admin. Everyone else has to be added in two places: in Entra (Enterprise applications, **Touchdown live view**, Users and groups) and on the builder page, as admin or viewer.

   **Upgrading from a version without the builder?** After this run only you can open the live view. Add the others on the builder page.

   You can run it again at any time. The time zone and how long policy records are protected stay as they are, unless you give `-TimeZone` or `-RecordRetentionDays`. The first time they are `America/Chicago` and 365 days. To protect records for a shorter time than now, also add `-ShortenRecordRetention`.

   What you changed in Azure also stays: how long the log workspace keeps data, its daily limit, the kind of storage, the network limits of the two storage accounts, and the size of the server. So do the Intune certificates the relay trusts already. The script says what it keeps. To trust only the certificates in your file, add `-OnlyFileCertificates`.

   **Was the Key Vault deleted?** Azure keeps its name for a while. The script asks if it may bring the old one back.

   **Was an app deleted and made again?** Run the script again. It gives the new app its rights and tells you about the old ones that are left. If you send alerts by email, also run `Add-TouchdownAlerts.ps1` again.

   Runs not heard from for 30 days are taken off the live page's table, in small batches. Use `-RunDays` for another number. Policy records and the history in Log Analytics are not touched.

   If it warns that Azure does not list a function, restart that app in the Azure portal.
3. **Set up alerts.** Run this and answer the questions. It ends with a test message.
   ```powershell
   .\Azure\Add-TouchdownAlerts.ps1
   ```
   - **Teams:** you paste a link you make in the channel (Workflows, **Send webhook alerts to a channel**). Touchdown gets no permissions in Teams. Add your email address when it asks, and Teams mentions you in each message.
   - **Email:** messages come from one mailbox you pick, and Touchdown cannot send from any other. You need to be an Exchange Administrator. To move to another mailbox the script asks first, because places that use the old one stop getting messages until you set them up again.
   - **A daily summary:** pick email, then "A daily summary at 7 AM". See [The daily summary](#the-daily-summary).

   For another Teams channel, or for Slack, open the builder page and choose **Alerts**. The page shows how to make the link, what the message looks like, and sends a test. Email is added with the script above.
4. **Edit the checklist and build.** This opens the checklist in Notepad. Save it, then press Enter in PowerShell.
   - Put your own addresses in `ticketUrl` (help desk) and `linkUrl` (policy). Nothing is built while one still says CHANGE-ME. No help desk website? Take the `ticketUrl` line out.
   - Make sure the items match what you really install.
   ```powershell
   .\Build-TouchdownPackage.ps1 -Edit -RelayUrl https://touchdown-relay-xxxx.azurewebsites.net -Upload -TenantId <test tenant>
   ```
5. **Put the checklist online,** so you can use the builder page. This also uploads the built-in checklist, which the builder compares with.
   ```powershell
   .\Azure\Set-TouchdownChecklist.ps1 -StorageName <records account>
   ```
6. **Assign it** in Intune as Required.
   - Classic Autopilot: assign to the device group your group tag feeds.
   - Device preparation: assign to the device group in your policy, and add Touchdown to the policy's app list.
7. **Let it through Zscaler.** Turn off SSL inspection for the relay address. Inspection breaks the certificate check, so reports would never arrive.

## Make test machines

```powershell
.\Lab\New-TouchdownLab.ps1 -TenantId <test tenant> -ProductionTenantId <production tenant> -IsoPath C:\path\your.iso -GroupTag <tag> -Count 2 -VMFolder C:\VMs
```

Then let this run the test. It answers the installer questions, lowers the memory, types the email at sign-in and prints PASS or FAIL for each part. You enter the pass and PIN when it says YOUR TURN.

```powershell
.\Lab\Start-TouchdownTest.ps1 -User <test user> -SubscriptionId <id>
```

It can make the machines too, instead of the first command. Add `-New 2 -TenantId <test tenant> -IsoPath C:\path\your.iso -GroupTag <tag> -VMFolder C:\VMs`. It has no `-ProductionTenantId`, so check the tenant yourself.

`New-TouchdownLab.ps1` builds the machines, waits for your ISO to upload the hash, sets your group tag, waits for the profile, and restarts each one into setup. You sign in as a test user.

- **Your ISO must point at the test tenant.** The tenant is set inside its upload script, not here. If the ISO shows a tag menu, pick no tag. The lab sets the right one afterwards. A wrong tag could bring in the wrong profile first.
- **Production uses classic Autopilot with group tags**, so that is the default and the only path the readiness check asks for. `-Mode DevicePrep` (v2, plain Windows 11 ISO) is there if you ever want to try it.
- Remove everything later with `-TenantId <test tenant> -Remove`. It asks before each machine.

## Is it ready for production?

```powershell
.\Lab\Test-TouchdownReadiness.ps1 -List
```

**Build the version you want to release first, and sign it** with `-CertificateThumbprint`. Every build raises the version, and a hand test only counts for the version it was done on. To build again without raising it, add `-Bump None`.

Work through that list. Record each one as you go:

```powershell
.\Lab\Test-TouchdownReadiness.ps1 -Record reboot -Result pass -Note "TD-AP-1"
```

Then ask for the verdict:

```powershell
.\Lab\Test-TouchdownReadiness.ps1 -TenantId <test tenant> -SubscriptionId <id> -LiveViewUrl https://touchdown-live-xxxx.azurewebsites.net
```

It says READY only when every check passed on the exact version you are about to release.

## Move to production

Production gets its own relay, live view, channels and history. Nothing is shared with test.

1. Run steps 1 to 3 above with the production tenant.
2. For each release, make a fresh copy of the tested checklist, so the production address never ends up in your test one:
   ```powershell
   Copy-Item .\touchdown.json .\touchdown.production.json
   ```
3. Build from the copy. `-Bump None` keeps the version you tested, so your hand tests still count.
   ```powershell
   .\Build-TouchdownPackage.ps1 -ConfigPath .\touchdown.production.json -OutputFolder .\Output\Production -Bump None -RelayUrl <production relay> -CertificateThumbprint <thumbprint> -Upload -TenantId <production tenant>
   ```
   Laptops must already trust that certificate as a Trusted Publisher, or Windows will not run the scripts.
4. Put that checklist online:
   ```powershell
   .\Azure\Set-TouchdownChecklist.ps1 -StorageName <production records account> -Path .\touchdown.production.json -BuiltInPath .\Output\Production\Touchdown-PlatformScript.ps1
   ```
5. Assign to IT staff first, then a small group, then everyone. Give each a week. Turn off Zscaler inspection for the production relay address too.
6. Add the two scripts in `Remediation` to Intune as one remediation (SYSTEM, 64-bit).

## Where things are on a laptop

| What | Where |
|---|---|
| Log, audit log and certificate | `C:\ProgramData\Touchdown\Logs` (open `Touchdown.log` in CMTrace, as an administrator) |
| Event Viewer | Application log, source Touchdown, IDs 1000 started, 1001 done, 1002 slow, 1003 failed |
| Installed marker | `HKLM\SOFTWARE\Touchdown` |

After one person finishes, everything but the logs and the marker is removed. If there is a policy, Touchdown stays until it is accepted. To show it to every new person on a laptop, set `runFor` to `everyUser`.

## New computers only

Touchdown checks one time, when Intune installs it: has anyone used this computer before?

- **Nobody yet, or the first person signed in less than a day ago:** it installs.
- **Anyone else:** it is skipped. No window, no files, no tasks. Only a small registry note stays, so Intune says Installed and stops trying.

Make Touchdown a required app that the Enrollment Status Page waits for. Then it installs before the person reaches the desktop. If it arrives more than a day late, it is skipped.

The built-in Administrator does not count as a person. Any other admin account does.

To test on a computer already in use, run `Install-Touchdown.ps1 -AnyDevice`. To turn the rule off for everyone, set `newDevicesOnly` to `false`.

## If something goes wrong

| Problem | What to do |
|---|---|
| Stuck on one laptop | Run the remediation on that device. The checklist starts over. |
| Nothing reaches the relay | Look for `send-delayed` in the audit log. `HTTP 403` means the certificate was refused. No code means the network or Zscaler. |
| Relay refuses real laptops | In `touchdown-logs`, search `FunctionAppLogs` for "Refused". It says why. If it names an issuer you have not saved, run `Export-IntuneCa.ps1` on that laptop, and deploy again with the new file. The certificates the relay trusts already stay. |
| A message never reached Teams | The finish message waits until the person finishes or closes the window. If the computer is shut down with the window still open, it is sent at the next sign-in. Messages are tried 8 times, then kept in the `touchdown-notify-poison` queue for 7 days. One computer also sends at most 30 messages in 24 hours, and no start message after 10 new runs. |
| The deploy script says a place cannot be moved | One of your alerts has a link or setting the new list does not take. Nothing was changed and alerts still work. Repair or remove that place with `Set-TouchdownWebhook.ps1`, then run the deploy script again. |
| A run from one computer is missing | After 200 new runs in 24 hours the relay drops the rest, except policy answers. Search `FunctionAppLogs` for "DROPPED". |
| A computer gets `HTTP 503` for hours | It passed 40 policy answers or 5,000 events in 24 hours. Search `FunctionAppLogs` for "HELD BACK". Nothing is lost: it keeps everything and sends it when the 24 hours are over. No normal setup comes near this. |
| Times say UTC | The time zone in the relay's settings is not known. Run the deploy script again with `-TimeZone`. |
| Nobody can open the live view or the builder | `.\Azure\Set-TouchdownAdmin.ps1 -StorageName <records account>` makes you an admin. Add `-User sam@contoso.com` for someone else. |

**Never turn off "client certificate required" on the relay app.** Without it, a caller could fake the certificate.

## The daily summary

An email every morning at 7:00 AM with every setup of the day before: who, which computer, how long it took, what failed, and the policy answer with its record. The same rows are attached as a file for Excel. When there were no setups, no email comes.

1. If your relay is from before this, run the deploy script again.
2. Run `.\Azure\Add-TouchdownAlerts.ps1`, pick **Send alerts by email**, then **A daily summary at 7 AM**.
3. Do not want to wait for the morning? This sends yesterday's now:
   ```powershell
   .\Azure\Send-TouchdownReport.ps1
   ```
   Add `-Day 2026-12-27` for another day, and `-Name <place>` when there is more than one place. You can go back as far as runs are kept, 30 days by default.

The deploy script changes the hour with `-ReportHour 6`, and `-ReportWhenQuiet` also sends an email when there were no setups. The time zone is the one for all messages (`-TimeZone`).

It has names and computer details in it, so think about who gets it.

## Find a policy record

```powershell
.\Azure\Get-TouchdownRecord.ps1 -StorageName <records account> -Person sam@contoso.com -Save C:\Records
```

Search with `-RecordId`, `-Person`, `-ComputerName`, `-Serial`, or `-From` and `-To`. Without `-Save` it only shows a list. It cannot change anything.

You need the role **Storage Blob Data Reader** on the container `policy-records` in the records account. Being Owner is not enough. In the Azure portal, open the container, then Access Control (IAM), Add role assignment.

## Change the checklist without a rebuild

The easy way: open the live view as an admin and choose **Change Touchdown**. Change the logo, wording, apps, policy or timing, look at the drawing, and publish. Computers ask for it every 15 minutes. Earlier versions are kept, so you can go back.

On the People tab, choose who is an admin and who is a viewer. New people and groups also have to be added in Entra: Enterprise applications, `Touchdown live view`, Users and groups.

To try the page without Azure, run `node Dev\Start-DevBuilder.mjs` and open `http://127.0.0.1:8797/builder`.

Or do it with a script:

```powershell
.\Azure\Set-TouchdownChecklist.ps1 -StorageName <records account>
```

Add `-CheckOnly` instead of `-StorageName` to only check it. Computers refuse an online checklist that opens a program, opens something by itself or starts a task that the built-in one does not have. The script compares the two and says what would be refused. It takes the built-in one from the last package you built here. If your computers have another one, point to it with `-BuiltInPath`.

If the policy is a document behind a link, upload it with `-PolicyFile` so each record can keep a copy. Use PDF or Word: a web page (.html) never gets a fingerprint, so no copy is kept.

Run the script again after you build and roll out a new package, so the builder knows what the new built-in checklist allows.

## Set up the policy

The policy is the `accept` part of `touchdown.json`. Type the wording there, or link to a document. You can also allow declining, make an answer required, or sign people out when they decline. Signing out is forced, so unsaved work is lost. Each setting is explained in [the policy step](Docs/ARCHITECTURE.md#46-the-policy-step).

## Good to know

**Site and "Imaged at".** The live page shows a site for each computer: its Autopilot group tag. A computer without a tag gets the approximate place where it was set up, like "Austin, Texas". You do not have to set up anything. Open a computer to see "Imaged at (approximate)".

- The place comes from the internet address, so it is a guess. It can be a town nearby, or only the country.
- On a VPN it shows where the VPN is. For someone at home it shows the area they live in. Tell your staff about that.
- To switch it off, run `Deploy-TouchdownRelay.ps1` with `-ImagedAt:$false`. It stays off on later runs until you use `-ImagedAt`. Places that were saved before stay until their setups are removed from the table.

- **What a green check proves.** The checks run as the person, so someone determined could fake a green tick on their own laptop. The certificate proves which device it is. The user name and the results are what the laptop reports. Treat it as a setup record, not a security control.
- **Cost.** The relay needs the Azure Basic plan, because the cheaper plan does not support device certificates. Expect around 13 dollars a month plus pennies for storage. Check the Azure price calculator for your region.
- **Before the desktop.** The window starts at the desktop. The live view already shows device setup before that, if Touchdown is installed during Autopilot.

## Pretend run

Make a folder with a copy of `touchdown.json`, a copy of `touchdown.schema.json` and an empty `Drop` folder inside. Set `relayUrl` in the copy of `touchdown.json` to `http://localhost:8787`. Then, in two windows:

```powershell
powershell -ExecutionPolicy Bypass -File .\Client\Send-Touchdown.ps1 -Root C:\path\folder -NoCleanup
```

```powershell
powershell -STA -ExecutionPolicy Bypass -File .\Client\Start-Touchdown.ps1 -Root C:\path\folder -Force -StatePath C:\path\folder\state.json
```

Run all tests with `pwsh -File .\Tests\Run-Tests.ps1`.
