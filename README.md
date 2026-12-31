# Touchdown

When someone gets a new computer and reaches the desktop, a small window shows what is left to do. Steps turn green as they finish. A company policy can be the last step.

IT sees every setup on a web page while it happens, starting during Windows Autopilot. Alerts go to Teams, Slack or email when a setup starts, is done with pre-provisioning, resumes after it, finishes, takes too long, does not finish or goes quiet, and when a policy is answered.

Everything runs in your own Microsoft tenant and your own Azure subscription. The people who make Touchdown have no access to it and receive no data.

![The Touchdown window on a new computer: steps for the person, apps that install on their own, and the policy](Docs/window.png)

![Live: every setup in progress, with its stage, apps and network](Docs/live.png)

The people and computers in all pictures are made up.

**On this page:** [How it works](#how-it-works) · [What you need](#what-you-need) · [Set up Touchdown](#set-up-touchdown) · [Add the script in Intune](#add-the-script-in-intune) · [The pages](#the-pages) · [Alerts](#alerts) · [The policy](#the-policy) · [Update, check, go back and remove](#update-check-go-back-and-remove) · [Move to production](#move-to-production) · [Good to know](#good-to-know) · [If something goes wrong](#if-something-goes-wrong)

## How it works

1. **The window** runs as the person. It checks each step on the checklist every 5 seconds.
2. **The sender** runs in the background on the same computer. It keeps a log and sends news to Azure within seconds. Without a network it saves everything and tries again.
3. **The relay** runs in your Azure. It only accepts computers that have a certificate from Intune and are in *your* Intune.
4. **The pages** show IT what is going on. Only people you add can open them.

No password or alert link is ever on a computer.

## What you need

| | |
|---|---|
| **In Azure** | Owner on the subscription. Or Owner on an empty resource group called `rg-touchdown`, when the Azure services Touchdown needs are switched on already |
| **In Microsoft Entra ID** | Global Administrator. Or both Privileged Role Administrator and Cloud Application Administrator. If you use PIM, switch the roles on before you start |
| **In Intune** | Permission to add a platform script. Computers that go through Autopilot |
| **On your computer** | PowerShell 7.5 or newer: `winget install Microsoft.PowerShell`. Setup offers to install the one module it needs, `Az.Accounts` |
| **The Intune certificates** | Setup reads them from your computer when it is in Intune. If it is not, run `Azure\Export-IntuneCa.ps1` on one that is, and copy `intune-ca.pem` into this folder. It holds nothing secret |
| **Cost** | About $13 a month for the App Service Basic plan, plus a little for storage and logs. Check the [Azure pricing calculator](https://azure.microsoft.com/en-us/pricing/calculator/) for your region |
| **Time** | About 6 minutes for the build in Azure, plus a few questions. Then set up one test computer |

Touchdown works in the commercial Microsoft cloud. Azure Government and Azure in China are not supported.

**Start in a test tenant** if you have one. Version 1.2.0 is tested with made-up data. A full run in a real Azure subscription is not done yet. [TASKS.md](TASKS.md) lists what is still to prove.

## Set up Touchdown

Unpack the ZIP and double-click `Setup.cmd`. Or run this in PowerShell 7:

```powershell
.\Start-TouchdownSetup.ps1
```

You sign in once, in the browser. Setup checks what is needed, asks a few questions, and shows everything it will make and what it costs. **Nothing is made before you say yes.** Then it:

1. Builds the Azure side.
2. Adds alerts in Teams, if you want them.
3. Publishes a starter checklist, on a first setup only: Company Portal, OneDrive, Microsoft 365 Apps and Microsoft Teams.
4. Makes the script for Intune.
5. Waits for your first computer to report.

Good to know while you do this:

- **Choose the region with care.** Azure cannot move it later. Setup suggests one from the time zone of your computer.
- **You become the first admin.** Nobody else can open the pages until you [add them](#add-people).
- **Setup stopped, or you closed it?** Start it again. It finds what is in Azure and continues. If removing stopped halfway, it offers to finish that.
- **Your account gets access to the checklist and the alert links only while Setup runs.** Setup takes it away at the end. If the window is closed in the middle, that access can stay. An update with Setup, a day later or more, takes it away.

For choices Setup does not ask about, such as how long records are kept, see [deploying with more options](Docs/ARCHITECTURE.md#deploying-with-more-options).

## Add the script in Intune

Setup makes `Output\Touchdown-PlatformScript.ps1`. It never puts it in Intune and never assigns anything. You choose the computers.

1. In the Intune admin center, open **Devices**, **Scripts and remediations**, **Platform scripts**. Choose **Add**, then **Windows 10 and later**.
2. Name it `Touchdown` and choose the file.
3. Set these three:

   | Setting | Choose |
   |---|---|
   | Run this script using the logged on credentials | **No** |
   | Enforce script signature check | **No**. Choose Yes only when you sign it, see [Move to production](#move-to-production) |
   | Run script in 64 bit PowerShell Host | **Yes** |
4. Assign it to a small group of new test computers.

**Let it through your web filter.** If you use Zscaler or another filter that inspects traffic, turn off SSL inspection for the relay address. Setup shows that address. Inspection breaks the certificate check, so reports would never arrive.

**Make sure the checklist fits.** Every required app on the checklist must really be assigned to these computers. Otherwise Touchdown waits for something that never comes.

### Only new computers

Touchdown looks one time, when Intune installs it, whether somebody has used the computer before.

- **Nobody yet, or the first person signed in less than a day ago:** it installs.
- **Anyone else:** it is skipped. There is no window, and only a small note in the registry stays.

The built-in Administrator does not count as a person. Any other account does. To test on a computer that is already in use, run `Install-Touchdown.ps1 -AnyDevice`.

### Add people

Each person who may open the pages has to be added in two places:

1. In **Settings**, under **People**, as an admin or a viewer.
2. In the Microsoft Entra admin center, under **Enterprise applications**, **Touchdown live view**, **Users and groups**.

A viewer sees how setups are going. An admin can also open policy records and change everything in Settings. Adding an admin by address is an invitation: it works at the first sign-in within 7 days. If it runs out, set the role again under People.

## The pages

One sign-in opens all four. The links are at the top of each page.

| Page | What it is for |
|---|---|
| **Live** | Every setup of the last 7 days (or 1 or 30), under In progress, Pre-provisioned, Needs attention and Finished. Open a computer for its stages, details, apps, scripts and log. Export the list or a log, or copy a link to what you see |
| **Metrics** | The last 1, 7 or 30 days: typical duration, setups without problems, the top problems, slow stages and apps, sites and policy answers. No names of people or computers |
| **Settings** | Admins only. Change what new computers show, choose who gets alerts, and say who may open the pages |
| **Wall display** | Totals for a screen on the wall. No names of people, computers, models or locations |

A **site** is the Autopilot group tag of a computer. Without a tag it is the approximate location where the setup started, like "Austin, Texas". You do not have to set up anything for that.

![Metrics: typical duration, top problems, stages, apps and sites](Docs/metrics.png)

### Settings

Change the look, the wording, the apps and steps, the policy and the timing. A preview shows the window while you work. Then choose **Review and publish**. New computers get the change within about 15 minutes, without a new script. **History** keeps the earlier versions, so you can go back.

An online checklist has less power than the one built into the script. It cannot open a program, start a task or run a script that the built-in one does not have. When you need that, change the built-in one: see [the online checklist](Docs/ARCHITECTURE.md#45-the-online-checklist).

![Settings: the look of the window, with a preview](Docs/settings.png)

### Wall display

Open `/wall` on the screen, or choose **Wall display** on another page.

- It needs the same sign-in as the other pages. Your sign-in settings in Microsoft Entra ID decide how long a screen can run before somebody has to sign in again.
- `/wall?site=Austin` shows one site. `/wall?theme=light` is the light look.
- A site is named only when 3 or more computers of the last 7 days have that group tag. The rest is under Other. Do not put the name of a person in a group tag.
- Press Escape or click the logo to go to Live.

![Wall display: totals, stages and sites](Docs/wall-display.png)

## Alerts

There are nine: **Setup started**, **Pre-provisioning done**, **Setup resumed**, **Ready to work**, **Taking too long**, **Setup did not finish**, **Gone quiet**, **Policy accepted** and **Policy declined**. Each alert place gets the ones you choose.

- **Teams and Slack:** in **Settings**, under **Alerts**. You paste a link that you make in the channel, and send a test. Setup can add the first Teams channel too. Touchdown gets no permissions in Teams or Slack.
- **Email:** run `.\Azure\Add-TouchdownAlerts.ps1` and answer the questions. You need to be an Exchange Administrator. Touchdown can only send from the one mailbox you choose.
- **The daily summary:** one email at 7 AM with every setup of the day before, and the same rows as a file for Excel. Run the same script, choose email, then the daily summary. It has names and computer details in it, so think about who gets it.
- **Pre-provisioning done** means that Autopilot set up a computer before anyone signed in. Press Reseal, then hand it over. **Setup resumed** follows when that computer is switched on again. A place you already have gets them after you turn them on in **Settings**, under **Alerts**.
- **Gone quiet** means that a computer stopped reporting during setup. A new place gets it when you choose every alert or problems. For a place from before 1.2.0, turn it on in **Settings**, under **Alerts**.

More in [alerts](Docs/ARCHITECTURE.md#62-alerts) and [the daily summary](Docs/ARCHITECTURE.md#the-daily-summary).

## The policy

The window can ask the person to accept a policy, typed in or behind a link. You can allow declining and ask for a reason. Each answer becomes a policy record that admins can open and print. Azure protects it for 365 days by default.

The starter checklist has no policy. Add one in **Settings**, under **Policy**.

Two choices are strict, so they work only when the checklist inside the script has them on as well:

- `mustAnswer`: the window cannot be closed until the person answers.
- `signOutOnDecline`: declining signs the person out by force. **Unsaved work is lost.** The window warns first.

Both are on in `touchdown.json`, the full example, and are not in the starter checklist. To use them, build the script from `touchdown.json`: see [building it yourself](Docs/ARCHITECTURE.md#building-it-yourself). Each setting is explained in [the policy step](Docs/ARCHITECTURE.md#46-the-policy-step).

A record proves which computer sent the answer. It does not prove who was sitting at it. To search and download records, see [policy records](Docs/ARCHITECTURE.md#63-policy-records).

## Update, check, go back and remove

Start Setup again. It finds Touchdown and shows a menu.

| To do this | Choose it in the menu, or run |
|---|---|
| Update to a newer Touchdown | Unpack the new ZIP and start Setup there, or `.\Start-TouchdownSetup.ps1 -Update`. Then replace the file of the platform script in Intune. Your checklist, alerts, people, records and Azure settings stay |
| Check that everything works | `.\Start-TouchdownSetup.ps1 -Check` |
| Add or test alerts in Teams | The menu, or **Settings** |
| Make the script for Intune again | The menu. The checklist that is online goes inside. If there is none, Setup asks. If Azure has an older version, Setup updates it first |
| Remove Touchdown | `.\Start-TouchdownSetup.ps1 -Remove`. It shows what goes and what stays, and asks for the name of your company. **Policy records are never deleted.** Stopped halfway? Run it again |

**Update Azure first,** then the script in Intune.

**On a schedule:** `.\Start-TouchdownSetup.ps1 -Check -Yes -TenantId <company>` asks nothing. The exit code is 1 when something fails. `-Update -Yes` also asks nothing. It stops before changing anything when it would need an answer.

**Go back to an earlier version.** Each deployment keeps what it uploaded in `Output\Deployed\<version>`. This puts one back:

```powershell
.\Azure\Deploy-TouchdownRelay.ps1 -TenantId <tenant> -SubscriptionId <id> -Package .\Output\Deployed\1.2.0
```

Only the code in Azure goes back. Settings, records, alerts and computers do not change. There is no saved copy of versions before 1.2.0.

**Coming from a version before 1.2.0?** Run the update once. The lists of people and alert places move to a storage place of their own, and nothing is lost. The pages can take up to 10 minutes to open, because new access in Azure needs that time. Is there no checklist online? Then your computers keep the one inside their script, unless you choose another in Setup.

## Move to production

Production gets its own Azure side, pages, alerts and history. Nothing is shared with test.

1. **Test first.** Work through the list of `.\Lab\Test-TouchdownReadiness.ps1 -List`. More in [ready for production](Docs/ARCHITECTURE.md#ready-for-production).
2. **Run Setup and sign in to the production company.** Add the alerts and the people there.
3. **Sign the script.** You need a code signing certificate that your computers already trust as a Trusted Publisher. Setup makes a script that is not signed, so build this one yourself:
   ```powershell
   Copy-Item .\touchdown.json .\touchdown.production.json
   ```
   Put your own checklist, addresses and policy in that copy. Then build. `-Bump None` keeps the version you tested.
   ```powershell
   .\Build-TouchdownPackage.ps1 -ConfigPath .\touchdown.production.json -OutputFolder .\Output\Production -Bump None -RelayUrl <production relay> -CertificateThumbprint <thumbprint>
   ```
4. **Publish that checklist.** This also tells Settings what the new script allows:
   ```powershell
   .\Azure\Set-TouchdownChecklist.ps1 -StorageName <production records account> -Path .\touchdown.production.json -BuiltInPath .\Output\Production\Touchdown-PlatformScript.ps1
   ```
5. **Add the script in Intune,** the same way as in test. You can now set **Enforce script signature check** to Yes.
6. **Assign it in steps:** IT staff first, then a small group, then everyone. Give each step a week.
7. **Add the remediation.** Put the two scripts in `Remediation` in Intune as one remediation (run as SYSTEM, in 64-bit PowerShell). It finds a setup that is stuck and starts its checklist over.

**For the next release,** start from the checklist that is in use, because somebody may have changed it in Settings. It is the file `touchdown.json` in the container `touchdown-config` of the records account. To download it in the Azure portal you need the role Storage Blob Data Reader there.

## Good to know

- **A green check is not a security control.** The checks run as the person, so somebody determined could fake one on their own computer. The certificate proves which computer it is. The person and the results are what the computer says. Use Intune compliance to decide which computers are safe.
- **The approximate location is on by default.** It comes from the internet address, so it is a guess. A VPN shows another place. For somebody at home it shows the area they live in. Tell your staff about it, or turn it off: run `Azure\Deploy-TouchdownRelay.ps1` with `-ImagedAt:$false`.
- **When it is done, Touchdown removes itself.** Only the logs and a small registry note stay. With a policy it stays until the policy is accepted.
- **Where the logs are:** `C:\ProgramData\Touchdown\Logs`. Open `Touchdown.log` in CMTrace as an administrator.
- **Your own logo, color and words** are in Settings. On Windows 11 the wallpaper shows through the window softly. You can turn that off under Look.

### See it without Azure

This plays a whole setup with pretend progress. Nothing is checked or sent:

```powershell
powershell -STA -ExecutionPolicy Bypass -File .\Dev\Show-Window.ps1
```

With [Node.js](https://nodejs.org) you can also try all pages with made-up data. Run `node Dev\Start-DevBuilder.mjs` and open `http://127.0.0.1:8797/cases`.

## If something goes wrong

**Start with the check:** `.\Start-TouchdownSetup.ps1 -Check`. It shows OK, WARN or FAIL for each part, and what to do.

| Problem | What to do |
|---|---|
| One computer is stuck | Run the remediation on it from Intune. The checklist starts over |
| No window on a computer | Look at `Status` in `HKLM\SOFTWARE\Touchdown`. `skipped` means that the computer was already in use. No such key means that Intune did not install it yet |
| A computer is not on Live | Look for `send-delayed` in `C:\ProgramData\Touchdown\Logs\touchdown-audit.jsonl`. `HTTP 403` means that the certificate was refused. No code means the network or the web filter |
| Live says that reports were refused | The note says why. For an unknown issuer, run `Azure\Export-IntuneCa.ps1` on that computer, copy the file here and update |
| An alert did not arrive | Send a test in Settings, under Alerts. After 8 tries an alert waits for 7 days, and Live says how many wait. Repair the reason, then run `Azure\Restore-TouchdownQueue.ps1`. It shows them, and sends them again with `-Restore` |
| Nobody can open the pages | `.\Azure\Set-TouchdownAdmin.ps1 -StorageName <records account>` makes you an admin |
| Times are in UTC | Azure does not know the time zone. Run `Azure\Deploy-TouchdownRelay.ps1` with `-TimeZone` |

The full list is in [troubleshooting](Docs/ARCHITECTURE.md#10-troubleshooting).

**Never turn off "client certificate required" on the relay app.** Without it, a caller could fake the certificate.

## More documents

| Document | For |
|---|---|
| [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md) | How every part works, all Azure resources, all scripts, troubleshooting |
| [Docs/SECURITY-ARCHITECTURE.md](Docs/SECURITY-ARCHITECTURE.md) | An IT security review: permissions, data, threats and open gaps |
| [Docs/Instant-Updates.md](Docs/Instant-Updates.md) | Optional: news on Live the moment it happens, instead of every 3 seconds |
| [TASKS.md](TASKS.md) | What is done, what is next, and what only a real run can prove |

**Need help, or found a mistake?** Open an issue in this repository. Leave out names, computer names, tenant IDs and links from alerts. Send the lines of `-Check` along, after you look them over.
