# Setup guide

For an Intune admin who has never seen Touchdown. You do not need to be a developer. Work from top to bottom.

**On this page:** [1. What you end up with](#1-what-you-end-up-with) · [2. Before you start](#2-before-you-start) · [3. Run Setup](#3-run-setup) · [4. Add the script in Intune](#4-add-the-script-in-intune) · [5. Test on one computer](#5-test-on-one-computer) · [6. Make it yours](#6-make-it-yours) · [7. Going live](#7-going-live) · [8. When something goes wrong](#8-when-something-goes-wrong) · [9. Checklist to print](#9-checklist-to-print)

Names like `contoso.example`, `PC-0001` and `ab12cd34` are examples. Use your own.

> **Start in a test tenant if you have one.** A few parts are not proven in a real company yet. [TASKS.md](../TASKS.md) lists them.

## 1. What you end up with

- **On a new computer:** a small window that shows the person what is still being set up, and what they have to do.
- **For IT:** a web page that shows every setup while it happens, and alerts in Teams, Slack or email.
- **In your own Azure:** one resource group with everything in it. No password and no alert link is stored on a computer.

### What it costs in Azure

Setup makes these things in the resource group `rg-touchdown`:

| What | Size (SKU) |
|---|---|
| App Service plan, 1 instance. It runs both function apps: the relay and the pages | Basic **B1**, Linux |
| 3 storage accounts | **Standard_LRS** |
| Key Vault, for the alert links | **Standard** |
| Log Analytics workspace, for logs (30 days) and history (365 days) | Pay-as-you-go (**PerGB2018**) |

The plan is the main cost: about $13 a month, says Setup (December 2026). Storage and logs come on top, and depend on how many computers you set up. For the price in your region, look up these SKUs in the [Azure pricing calculator](https://azure.microsoft.com/en-us/pricing/calculator/).

Setup asks about one extra that costs money: an [email when Touchdown itself has a problem](#34-say-where-it-should-live), about $1.50 a month. [Instant updates](Instant-Updates.md) also cost money. They are off, and Setup does not ask about them.

## 2. Before you start

### Words used here

| Word | What it means |
|---|---|
| **Tenant** | Your company's own space at Microsoft. Many companies have one for testing and one for production |
| **Relay** | The small service Setup makes in your Azure. New computers send their news to it |
| **Live** | The page where IT watches every setup |
| **Platform script** | A script that Intune runs on computers. Touchdown gets onto a computer this way |
| **Pre-provisioning** | IT lets Autopilot do the long part first, before the person gets the computer |
| **Reseal** | The button at the end of pre-provisioning. It switches the computer off, ready to hand out |
| **SSL inspection** | A web filter opens secure traffic to look inside. Touchdown's traffic must be left closed |

### What to get first

| What | Why | Who can give it |
|---|---|---|
| **Azure: Owner** on the subscription. Contributor is not enough | Setup makes services and also gives them rights | Whoever manages your Azure subscriptions |
| **Entra: Global Administrator.** Or both **Privileged Role Administrator** and **Cloud Application Administrator** | Setup makes the sign-in for the pages, and lets the relay read devices in Intune | A Global Administrator |
| **Intune: the right to add and assign a platform script** | You add the script yourself. Setup never does | Your Intune administrator |
| **A test computer you may erase,** registered in Autopilot. For pre-provisioning: a real one with TPM 2.0, not a virtual machine | Touchdown skips computers that are in use | You. Microsoft shows [how to register one](https://learn.microsoft.com/en-us/autopilot/add-devices) |
| **An Autopilot profile and an Enrollment Status Page** (the Windows screen that shows setup progress), both assigned to that computer | Touchdown shows what Autopilot does. It does not replace it | You. Microsoft has a [tutorial](https://learn.microsoft.com/en-us/autopilot/tutorial/pre-provisioning/azure-ad-join-workflow) |
| **A device group** with only that computer in it | The script goes to this group | Whoever manages groups in Entra |
| **A test person** with licenses for Intune and Microsoft 365 Apps | Somebody has to sign in on the test computer | Whoever assigns licenses |
| **PowerShell 7.5 or newer** on your own computer | Setup runs in it | You: `winget install Microsoft.PowerShell` |
| **The Intune certificates** | The relay uses them to know your computers | You, see [below](#the-intune-certificates) |
| **Your network team** | They turn off SSL inspection for the relay. You get the address in [3.6](#36-read-the-plan-and-say-yes) | Tell them now that it is coming |

**Only if you want it:**

| For | You need |
|---|---|
| Alerts in Teams | A channel where you may add a workflow. Ask the owner of the team |
| Alerts by email | An Exchange Administrator. The script can make the shared mailbox, which needs no license |
| Letting in whole groups instead of single people | Entra ID P1 |
| The remediation, which repairs a computer that is stuck | Windows Enterprise E3 or E5, Education A3 or A5, or VDA for the people who use the computers. See [Microsoft's list](https://learn.microsoft.com/en-us/intune/device-management/tools/deploy-remediations#licensing) |
| A signed script in production | A code signing certificate your computers trust. Signing is recommended for production, not required. See [part 7](#7-going-live) |

**Do you use PIM** (roles you switch on for a few hours)? Switch them on before you start Setup.

**You cannot get Owner on the subscription?** Ask for an empty resource group called `rg-touchdown`, with Owner on it. Somebody must also register these resource providers on the subscription: `Microsoft.Web`, `Microsoft.Storage`, `Microsoft.KeyVault`, `Microsoft.OperationalInsights` and `Microsoft.Insights`.

Touchdown works in the commercial Microsoft cloud. Azure Government and Azure in China are not supported.

### Get Touchdown and unpack it

> **To be filled in:** where to download the ZIP.

1. Right-click the ZIP and choose **Properties**. If there is a box **Unblock**, tick it and choose **OK**. Windows then does not warn about the files.
2. Right-click the ZIP again, choose **Extract All**, and pick a new folder, for example `C:\Touchdown`. This guide calls it the Touchdown folder.

**To run a command from this guide:** open the Touchdown folder in File Explorer, click the address bar, type `pwsh` and press Enter. PowerShell 7 opens in that folder.

### The Intune certificates

Every computer in Intune has a certificate. The relay needs the public certificates of its issuer. There is nothing secret in them.

| Your own computer | What to do |
|---|---|
| Is in Intune, in the tenant you set up | Nothing. Setup reads them from it |
| Is in Intune, but in **another** tenant | Make the file below, on a computer in the **right** tenant. Setup also takes the ones from your own computer, and shows a `WARN` line when it sees that it belongs to another company. You can go on: the relay still refuses computers that are not in your Intune |
| Is not in Intune | Make the file below |

**To make the file:** copy `Azure\Export-IntuneCa.ps1` to a computer that is in Intune. Open PowerShell there, go to the folder with the file, and run:

```powershell
powershell -ExecutionPolicy Bypass -File .\Export-IntuneCa.ps1
```

**It worked when** it says `Saved to` and a file name. Copy `intune-ca.pem` into the Touchdown folder, next to `Setup.cmd`.

**If it says** `This computer has no Intune certificate`, use another computer that is enrolled in Intune. In a new test tenant, enroll one first.

## 3. Run Setup

Nothing is made in Azure before you say yes in 3.6. You can close Setup and start it again at any time. It continues where it stopped.

### 3.1 Start

In the Touchdown folder, double-click `Setup.cmd`.

- **It worked when** you see `Touchdown setup` and `Nothing is changed until you say yes.`
- **Windows warns that it protected your PC:** the ZIP was not unblocked. Close the warning, then unblock and unpack the ZIP again as in part 2.
- **`Touchdown setup needs PowerShell 7`:** run `winget install Microsoft.PowerShell`, then start again.
- **`Some files of Touchdown are missing`:** unpack the whole ZIP again, into a new folder.

### 3.2 Let it check your computer

| Question | Answer |
|---|---|
| `It is free and comes from Microsoft. Install it now, for your account only? (Y or N)` Only when the Azure sign-in module is missing | **Y** |

- **It worked when** every line starts with `OK`.
- **`Windows did not allow the Azure sign-in module on this computer`:** a security rule blocks it. Use another computer, or ask the people who manage that rule.

### 3.3 Sign in

A browser window opens. Sign in with the account that has the roles from part 2.

| Question | Answer |
|---|---|
| `Is this the right account and company? (Y or N)` | Read the names. **Y** only when both are right |

- **Wrong company?** Answer N and sign in again. If it stays wrong, name the tenant:

  ```powershell
  .\Setup.cmd -TenantId 00000000-0000-0000-0000-000000000000
  ```

### 3.4 Say where it should live

| Question | Answer |
|---|---|
| `Subscription`, with a list. Only when you have more than one | The number of the right one |
| `Azure cannot move it later. Press Enter to keep it, or type another region` | **Enter**, when the region it names is near you |
| `Type a region near you, like West Europe or East US` Only when Setup has no suggestion | The name of the region nearest to most of your computers |
| `Press Enter to keep it, or type another, like America/Chicago` This is the time zone for alerts | **Enter**, when it is yours |
| `Email address, or Enter for none` Azure sends an email there when Touchdown itself has a problem, also when it cannot send alerts. About $1.50 a month | One address, like `it@contoso.example`. Or **Enter** for none |
| `Turn that on? Enter is no (Y or N)` This is Digital signage on a TV, with the computers and how far they are, and no names of people unless you turn them on for a TV. Three addresses then open without a Microsoft sign-in | **Enter**. You can turn it on [later](#put-digital-signage-on-a-tv) |
| `Turn looking up apps on? Enter is no (Y or N)` With it, you pick your apps from Intune in the Configurator and do not have to type them in. The pages then may read all apps in Intune | **Enter**, or **Y** when your security team agrees. You can turn it on [later](#look-up-apps-in-intune) |

- **`Your account has no Azure subscription`:** ask for Owner on one, or sign in with another account.

### 3.5 Read the check

Setup looks at your roles, the Azure services, the names and the Intune certificates. It changes nothing.

- **It worked when** there is no `STOP` line. `WARN` lines do not stop you, but read them.
- **`STOP` at Azure or Entra:** the line says which role is missing. Get it, or switch it on in PIM. Then start Setup again and sign in again.
- **`STOP` at Intune certificates:** see [the Intune certificates](#the-intune-certificates).

### 3.6 Read the plan and say yes

Setup shows everything it will make. The same text is in `Output\Touchdown-plan.txt`, for your security team.

**Send the relay address to your network team now,** because they need time. It is in the plan under `For your network team`, and looks like `touchdown-relay-ab12cd34.azurewebsites.net`. Ask them to allow it and to leave it out of SSL inspection, before your first test.

The address stays the same, unless you start Setup again with another subscription or group. Then send the new one.

| Question | Answer |
|---|---|
| `Build it now? (Y or N)` | **Y** |

The build has 6 parts and takes about 6 to 15 minutes.

- **It worked when** all six say `done`.
- **`FAILED`:** the lines below it say why, in plain words. What was made so far can stay. Repair the reason, then start Setup again. Common reasons are in [part 8](#8-when-something-goes-wrong). The full log is `Output\Touchdown-build.txt`.

### 3.7 Connect Teams

You can skip this with Enter and do it later in the Configurator.

First make the link, in Teams:

1. Open the menu (**...**) next to the channel. Choose **Workflows**.
2. Pick **Send webhook alerts to a channel** and follow the steps.
3. Copy the link at the end. Treat it like a password: anyone who has it can post in the channel.

| Question | Answer |
|---|---|
| `Paste the link here (it stays hidden), or press Enter to skip` | Paste it |
| `What should this alert place be called? Press Enter for "IT alerts"` | **Enter**, or a name you like |
| `Did it arrive in Teams? (Y or N)` | Look in the channel. **Y** when the test message is there |

- **The link is refused:** you probably copied the address of the channel. Make the link with Workflows, as above.

### 3.8 The checklist people see

| Question | Answer |
|---|---|
| `Your company's name, as people should see it. Press Enter for "Contoso"` | **Enter**, when that is the name people know |
| `Your help desk website, or press Enter for none` | `https://help.contoso.example`, or **Enter** |
| `Which websites may the checklist send people to?` | **Enter** for the suggested ones, or your own list, like `contoso.example, contoso.sharepoint.com`. Everything below a site counts too. Links to other websites are then refused. Names where anybody can have a page, such as `sharepoint.com`, `co.uk` or `forms.office.com`, are not taken. A forms website is always allowed as a whole, never only your own form, so link to a page of your own instead. `any` allows every website |

- **It worked when** it says `The checklist is online.`

You now have the starter checklist: Company Portal, OneDrive, Microsoft 365 Apps and Microsoft Teams. It has no policy.

### 3.9 The script is ready, and where your pages are

1. `Press Enter to open Intune in your browser`: press **Enter**. Intune opens, and so does the folder with `Touchdown-PlatformScript.ps1`.
2. Setup now waits for your first computer. Press **Q** to stop waiting. Nothing is lost.
3. Setup shows a summary with the addresses of your pages. It is saved as `Output\Touchdown-summary.txt`. **Keep these two addresses:**

   | Page | Address, with your own ending |
   |---|---|
   | **Live** | `https://touchdown-live-ab12cd34.azurewebsites.net/live` |
   | **Configurator** | `https://touchdown-live-ab12cd34.azurewebsites.net/builder` |
4. `Press Enter to open the live view`: press **Enter**. Right after the first build the pages can take up to 10 minutes to open.

## 4. Add the script in Intune

### 4.1 Check the apps first

In the [Intune admin center](https://intune.microsoft.com), open **Apps**, **All apps**. Look for each app on the checklist: Company Portal, Microsoft 365 Apps, Microsoft Teams, and OneDrive when it is not in your Windows image. Open it and look under **Properties**, **Assignments**.

Each one must be **Required** for your test computer or your test person. **If it is not, its step never turns green.** Then do one of these:

- **Your company uses the app:** add it in Intune, or add your test group under **Required**.
- **It does not:** take it off the checklist, in [5.1](#51-make-the-checklist-fit).

### 4.2 Add the script

1. In Intune, open **Devices**, **Scripts and remediations**, **Platform scripts**. Choose **Add**, then **Windows 10 and later**.
2. Name it `Touchdown`. Choose **Next**.
3. For the script location, choose `Output\Touchdown-PlatformScript.ps1`. Do not change that file.
4. Set these three. **Each one is the opposite of what Intune suggests.**

   | Setting | Choose | Why |
   |---|---|---|
   | Run this script using the logged on credentials | **No** | It has to run as the computer, before anyone signs in |
   | Enforce script signature check | **No** | The script from Setup is not signed |
   | Run script in 64 bit PowerShell Host | **Yes** | |
5. Leave scope tags as they are, unless your company uses them.
6. Under **Assignments**, add your test **device** group.
7. Choose **Add**.

**It worked when** the script is in the list and shows that it is assigned.

### 4.3 Who it reaches

- **Use a group of computers, not of people.** During pre-provisioning nobody is signed in, so a group of people comes too late.
- **Only new computers get the window.** New means: nobody signed in yet, or the first person did so less than a day ago. Others are skipped, and nothing opens there.
- **For a group that fills itself** by Autopilot group tag, make a dynamic device group with this rule. Put your own tag in place of `TEST`:

  ```text
  (device.devicePhysicalIds -any (_ -eq "[OrderID]:TEST"))
  ```

### 4.4 Get pre-provisioning ready

Skip this if you do not use pre-provisioning. Touchdown also works with normal Autopilot.

1. In Intune, open **Devices**, **Windows**, **Enrollment**, **Deployment Profiles**, and open your profile. Under **Properties**, set **Allow pre-provisioned deployment** to **Yes**.
2. Go back to **Enrollment** and open **Devices** under Windows Autopilot. Your test computer must be in the list, with **Profile status**: **Assigned**. This can take a while.

## 5. Test on one computer

**Plan most of a day.** Most of it is waiting. How long depends on your apps and your network, and with pre-provisioning there is a pause of 90 minutes in the middle.

### 5.1 Make the checklist fit

Do this before the test. Open the **Configurator**. The first time, it goes through six short steps. Nothing reaches a computer until you publish at the end.

- **Do you back up Desktop, Documents and Pictures to OneDrive?** If not, the OneDrive step turns red after 60 minutes. In step 3, **Sign-ins**, clear **Also wait until Desktop, Documents and Pictures are backed up** under **OneDrive**.
- **Is an app on the list that you do not use?** In step 2, **Apps**, clear the box before it.

You can skip the policy and the alerts for now. In the last step, check the list and choose **Publish**. **It worked when** it says `Published. New computers get it within about 15 minutes.`

### 5.2 The part IT does

Without pre-provisioning, go to 5.3.

1. Ask your network team if SSL inspection is off for the relay. Open **Live** on your own computer.
2. Connect the test computer to the network, by cable if you can. Switch it on. Choose the region and keyboard if Windows asks.
3. On the network page, choose your network, then **Next**.
4. **Stop at the page where you sign in with a work account.** Do not sign in, and do not press Next there.
5. Press the **Windows key five times**.
6. Choose **Pre-provision with Windows Autopilot**, then **Next**. (Windows 10: **Windows Autopilot provisioning**, then **Continue**.)
7. Check the company and the profile on the next page. Choose **Next**. (Windows 10: **Provision**.)
8. Wait for the **green screen**.
9. Choose **Reseal**. The computer switches itself off.

**If the screen is red,** it shows why. Live and the alert say it too. Repair it, then choose **Retry**, or **Reset** to start over.

### 5.3 The part the person does

**After Reseal, wait at least 90 minutes.** Microsoft asks for this when you test, so that the sign-in tokens of the computer are renewed properly.

1. Switch the computer on. Choose language and Wi-Fi if asked.
2. Sign in as the test person. Wait for the desktop.
3. The Touchdown window opens once Company Portal has started, or after 5 minutes. **No window after 15 minutes?** See [No window](#no-window).
4. Do the steps that ask for it: open Company Portal, and sign in to OneDrive.
5. When everything is green, close the window.

### 5.4 What you see, in order

| When | On Live | Alert |
|---|---|---|
| Intune has run the script, during device setup | The computer shows under **In progress** | **Autopilot enrollment started** |
| The green screen | It moves to **Pre-provisioned** and says to press Reseal | **Pre-provisioning completed** |
| You press Reseal | It waits to be handed out | None |
| The computer is switched on again | It stays under **Pre-provisioned** | **Setup resumed** |
| Somebody signs in | Back under **In progress** | None |
| The person reaches the desktop | The steps of the checklist | None |
| The person answers the policy, if you have one | The answer | **Policy declined**, or **Policy accepted**. The second is left out when **Ready to work** follows within 10 minutes at the same place |
| The person closes the finished window | **Finished** | **Ready to work**, or **Finished with problems** when something is still wrong. That one says what it is and what to do |

**With normal Autopilot,** the second, third and fourth lines are left out.

**After Finished with problems** the computer keeps looking at what was still open, for up to 24 hours with the computer on. When all of it is right, **Ready to work** follows by itself. It cannot do that for OneDrive, a check script or anything else that only the person's own window can see.

Three more alerts come only when there is a problem:

| Alert | When |
|---|---|
| **Running late** | After 2 hours with the computer on, or when a step is past its own limit |
| **No contact** | Nothing was heard for 30 minutes during a setup. 60 minutes when all apps are there and the computer was handed out |
| **Setup failed** | After 48 hours with the computer on, or after 14 days. A red screen gives **Pre-provisioning failed** |

**It worked when** the computer is under **Finished** and **Ready to work** arrived. If **Finished with problems** arrived, do what it says first. Then run the check:

```powershell
.\Setup.cmd -Check
```

Sign in, and answer **Y** if it asks `Give your account access while Setup runs?` Each line says `OK`, `WARN` or `FAIL`, and what to do. The result is saved in `Output\Touchdown-check.txt`.

### To test again on the same computer

1. In Intune, open **Devices**, **All devices**, and your test computer. Choose **Remove data**, **Wipe**. Leave the options off and choose **Wipe**. **This erases everything on that computer.**
2. Wait until the computer shows the first page of Windows setup.
3. Is it still under **All devices**? Delete it there. After pre-provisioning it cannot enroll again with the old record.
4. Leave it in the list of Windows Autopilot devices from [4.4](#44-get-pre-provisioning-ready). It needs that.

### To look at what happened

On **Live**, choose the computer. Its row opens and shows the apps, the scripts and the log. Lines in the log are red when something failed, yellow when something might be an issue, and green when something worked. **Details** next to a line shows what Windows or Intune wrote itself. **Download log** saves everything as one file, for a colleague or Microsoft support. Read it before you send it: names are taken out of Windows' own lines as well as possible, but the file says which computer and person it is about.

## 6. Make it yours

Open the **Configurator** from the top of any page, or with the address from [3.9](#39-the-script-is-ready-and-where-your-pages-are). Only admins can.

**What goes live when:** people and alerts count as soon as you save them. Everything that changes the window needs **Review and publish**, and then **Publish**. New computers get it within about 15 minutes. You do not need a new script.

Choose **Change** next to a part to open it. Settings you rarely need are under **More options** there.

![Configurator: everything on one page, with a preview of the window](settings.png)

### Add people

You are the first admin. Everyone else has to be added in **two** places.

**In the Configurator:**

1. Open **People**, then **Add a person or a group**, and choose which one it is.
2. For a person, type the work email, for example `sam@contoso.example`. For a group, type a name you will recognize and its **Object ID**. To find that ID, open the [Entra admin center](https://entra.microsoft.com), **Groups**, and the group. Copy **Object ID**.
3. Choose the role: **Viewer** (may look) or **Admin** (may change things and open policy records).
4. Choose **Add to the list**, then **Save people**.

**In Entra:**

1. Open **Enterprise applications**, search for **Touchdown live view** and open it.
2. Open **Users and groups**, then **Add user/group**.
3. Choose the same person or group, then **Select**, then **Assign**.

Only direct members of a group get in, not people in a group inside it. An admin added by email has to sign in within 7 days. After that, add them again.

### Connect Teams or Slack

1. Make a link in the channel. For Teams, see [3.7](#37-connect-teams). For Slack, make an incoming webhook. Its link starts with `https://hooks.slack.com/`.
2. In the **Configurator**, **Alerts**, choose **Add a channel**. Pick Teams or Slack and paste the link. A name for it is under **More options**.
3. Choose which alerts it gets. Save, then **Send a test**.

### Connect email

You need to be an Exchange Administrator, and Owner of the resource group `rg-touchdown`.

```powershell
.\Azure\Add-TouchdownAlerts.ps1
```

| Question | Answer |
|---|---|
| `Is this the right account and company? (Y or N)` | **Y** when it is |
| `What would you like to do?` | The number of `Send alerts by email` |
| `Which alerts?` | `Only problems` is a calm start. The daily summary is in this list too |
| `Which mailbox should alerts come from?` | `touchdown@contoso.example` |
| `Who should get them? Type email addresses with a comma between them` | `it@contoso.example` |
| `This needs Microsoft's Exchange module, for your account only. Install it now? (Y or N)` Only the first time | **Y**. Then sign in to Exchange |
| `touchdown@contoso.example does not exist. Make it as a shared mailbox? It needs no license (Y or N)` Only when it is new | **Y** |
| `Change it to touchdown@contoso.example? (Y or N)` Only when Touchdown already sends from another mailbox | **N**. Start again and use that other mailbox, because it can only use one |

For the daily summary it also asks:

| Question | Answer |
|---|---|
| `Include technical details: serial, model, Windows version and app errors? (Y or N)` | **Y** for IT, **N** for others |
| `What should this daily summary be called? For example: IT team` | `IT team` |

At the end it sends a test.

- **The first time, Exchange can take up to 2 hours** before the first email goes out.
- **Never give the app the permission `Mail.Send` in Entra.** It could then send from every mailbox. The script allows only this one.
- The **daily summary** comes at 7 AM. It has names and computer details in it, so think about who gets it.

### Send a report every day, week or month

You need to be an admin in Touchdown. Open the **Configurator**, then **Alerts**.

1. Choose **Edit** next to an email, or **Add an email**.
2. Under **Alerts about one computer**, choose **Failures only**, **Success and failures**, **Let me choose** or **No alerts**.
3. Turn on **Send a report**. Choose how often, the time and the format: HTML, Excel, CSV or PDF. Every month means on the 1st, with the month before.
4. Under **What is in it**, turn off what nobody needs, like the person or the policy answer.
5. Use **Download now** to see it first. Then choose **Save**, and **Send the report** to try it.

For another schedule, choose **Add an email** again. Each email has its own people, rhythm and format.

If Touchdown has never sent email before, someone who manages Exchange Online has to allow it once. Open **Allow Touchdown to send from this mailbox** and give them the line there. They run it in the `Azure` folder of Touchdown:

```powershell
.\Set-TouchdownMailbox.ps1 -Mailbox touchdown@contoso.example -RelayAppId <app ID> -RelayObjectId <object ID> -TenantId <tenant ID>
```

The script shows what it will do and asks first. At the end it checks that this mailbox is allowed and another one is not. To take it all away again, run it with `-Remove -RelayObjectId <object ID>`.

### Change the look

In the **Configurator**, open **Company** for the name, logo and color, and **Words and help** for the texts. A preview shows the window while you work. You can also click something in the preview to change it. Then publish.

### Add an app

1. In Intune, assign the app to the computers or the people.
2. In the **Configurator**, **Apps**, choose **Add another app**.
   - **You see your apps from Intune:** search, pick one or more, and choose **Next**. Look at what is filled in. Where it asks for a name, use the table below. Choose **Add**, then publish. You are done.
   - **You do not see them:** choose **Type an app in yourself**, and go on here. Or [turn that on](#look-up-apps-in-intune).
3. Type the name people see. Choose what to look for, and type its exact name.

   | What to look for | Its exact name |
   |---|---|
   | Installed app | As in Windows, **Settings**, **Apps**, **Installed apps**. A `*` at the end stands for anything |
   | Microsoft Store app | The package name, for example `MSTeams`. On a computer that has the app, run `Get-AppxPackage *teams*` in Windows PowerShell and copy **Name** |
   | Windows service | The **Service name** from Services. The display name does not work |
   | Open program | The name from Task Manager, **Details**, without `.exe` |
4. Leave **Setup waits for this** on if it has to be there before setup is finished. Choose **Add**, then publish.

**Is it wrong?** Open **History**, choose the version before, then **Go back to this one**, and publish.

### Look up apps in Intune

With this on, you pick apps from a list in the Configurator. Without it, you type them in. It is off until you turn it on.

**Ask your security team first.** The web app gets the right `DeviceManagementApps.Read.All`. It cannot change anything, but it can read all apps in your Intune, with their settings, install commands and groups. Every admin of the Configurator sees the names of all Windows apps. [More about this](SECURITY-ARCHITECTURE.md#looking-up-apps-in-intune).

1. Sign in with an account that is **Privileged Role Administrator** or **Global Administrator**, and **Owner** of the resource group.
2. Run `.\Setup.cmd -Update`, type **4** and answer **Y**. Press **Enter** to go on, and answer **Y** again.
3. Wait. It can take some hours before Azure passes the right on. Until then the Configurator says `Touchdown may not read your apps yet`.

- **It worked when** **Add another app** shows a list of your apps.
- **To turn it off,** do the same again. Setup takes the right away. Apps that are on your checklist stay. Azure can keep the old right for up to a day.

### Turn on the policy

1. In the **Configurator**, **Policy**, turn on **Ask people to accept a policy**.
2. Choose **Paste a link** or **Write it here**. A text file (.txt) can be read into the box.
3. Choose **Accept or decline** if people may say no. Then publish.

**They have to answer** and **Sign them out if they decline** do not work with the script from Setup. They must be in the script itself as well. Signing out loses unsaved work. To use them, read [the policy](../README.md#the-policy) first.

### Put digital signage on a TV

The TV shows how many setups are going on, need attention or are finished, and a line for each computer. It shows no names of people until an admin turns that on for the TV. It never shows an email address or a policy answer. It needs no Microsoft sign-in, only a code.

![Digital signage: four counters and a line for each computer](wall-display.png)

**Turn it on,** if you did not do that in Setup. Three addresses of the live view then open without a Microsoft sign-in: `/tv`, `/tv-code` and `/tv-data`. Ask your security team first. Then [change it in Setup](#change-digital-signage-the-address-or-the-email). In the deployment script, the switch for Digital signage on a TV is `-WallTv`.

**Add the TV:**

1. Open **Digital signage**. An admin sees all displays there. Choose **Add a display**.
2. Give it a name. Choose one site, or all sites. A TV for one site always shows that site and its computers, also when there is only one.
3. Choose **What it shows**: **List** has the counters and a line for each computer, **Big numbers** only the counters, and **Site at a glance** what can be handed out and what needs attention. **The week** has only numbers of the last 7 days. Your own screens and playlists are there too.
4. Choose how **Computers** are called. Take computer names only if they never say who uses the computer, like `PC-0001`. Take no computers, or **The week**, if visitors can see the screen.
5. Choose how long it gets **access**: 24 hours, 7, 30 or 90 days, or 1 year. And how long **the code works**: 24 hours or 1 hour.
6. Choose **Make a code**. Copy the link and the code now, because the code is shown only once. A copied link alone opens nothing.
7. Open the link in the browser of the TV and type the code. Make it the start page.

**Look after it:** the page has a small picture of what each display shows now, without names of people, and says which displays are online, late or offline (not seen for 15 minutes). Click a display to **Extend** its access, which can also make the time shorter, or to **Revoke** it. It then stops within a minute. **Open full screen** shows the board on your own computer. A TV needs a new code when its access has ended, or when it was off for 90 days. It says so on the screen when the end is near.

**Change a display:** click it. You can change its name, its site, what it shows, how computers are called and the colors. The TV has it within a minute and needs no new code.

**Let screens take turns:** open **Library** and choose **New playlist**. Add the screens, put them in order and choose how long each one stays. Nothing changes on a TV until you choose **Publish**. After that it can take up to a minute, and until then a TV can still show what it had. Then choose the playlist as what a display shows.

**Make your own screen:** open **Library** and choose **New screen**, or **Make a copy** below a template. Choose a layout and what each part of it shows. You can add a message at the bottom. The picture beside it follows each change, and no TV has it until you choose **Publish**. Policy answers also need to be turned on for each display, on its page.

**Many displays at once:** choose **New group**, what its displays show, and the displays. After that you change all of them in one place. Their site and the names they may show stay as they are on each display.

**Names of people** are off for every TV. To show who gets which computer, click the display, turn on **Names of people**, and confirm. Everybody who can see this screen can read who gets which computer, so keep it off where visitors come. Turn it off again in the same place. The names are gone within about 20 seconds, or after 3 minutes when the TV has no connection. The TV needs no new code. A TV without computers has no place for names. For one site it still shows the name of the site and a 1, also when that is a single computer.

A TV from before this choice keeps showing totals only, until you choose something else on its page.

## 7. Going live

### From one group to everybody

1. **Tell your staff about the approximate location.** Live shows roughly where a setup started, from the internet address. It is on by default. To turn it off, use these two lines. Skip the first one if `intune-ca.pem` is in the Touchdown folder already, or if your computer is not in Intune. The second one builds again:

   ```powershell
   .\Azure\Export-IntuneCa.ps1
   .\Azure\Deploy-TouchdownRelay.ps1 -TenantId 00000000-0000-0000-0000-000000000000 -SubscriptionId 00000000-0000-0000-0000-000000000000 -IntuneCaPath .\intune-ca.pem -ImagedAt:$false
   ```

   It stays off when you update.
2. **Is production another tenant?** Unpack the ZIP again into a **second new folder**, for example `C:\Touchdown-Production`. Do not copy `intune-ca.pem` or `Output` from the test folder. Get the [certificates](#the-intune-certificates) again, from the production tenant. Then start Setup there with the ID of that tenant: `.\Setup.cmd -TenantId 00000000-0000-0000-0000-000000000000`. Nothing is shared with test.
3. **Signing the script is recommended for production, not required.** Computers can then refuse a changed script. It is technical. Without it, use the script from Setup and leave **Enforce script signature check** on **No**, as in the test. To sign, follow [Move to production](../README.md#move-to-production).
4. **Work through the hand tests:**

   ```powershell
   .\Lab\Test-TouchdownReadiness.ps1 -List
   ```
5. **Widen the assignment in Intune in steps:** IT staff, then a small group, then everyone. Give each step a week.

Computers that are in use are skipped, so assigning to everyone does not open windows on them.

### Use an address of your own

You can skip this. The pages can have a name like `touchdown.contoso.example` instead of the long one.

1. Run `.\Setup.cmd -Update` and choose **Own address of the live view**, as in [the next part](#change-digital-signage-the-address-or-the-email). Type the name.
2. Setup shows two DNS records, a **CNAME** and a **TXT**, and leaves the address as it is for now. They are also in `Output\Touchdown-dns.txt`. Ask whoever manages your DNS to add both. The CNAME has to go straight to Azure, without a proxy. Answer **N** to the last question if you do not want to update now.
3. Do step 1 again when they are there. A new record can take an hour. If your domain has CAA records, they have to allow `digicert.com`.

Live is then at `https://touchdown.contoso.example/live`. The long address keeps working. TVs have to be added again under the new name. **Do you stop using the name, or remove Touchdown?** Delete both records, or somebody else could take the name over.

### Change digital signage, the address or the email

Run this in the Touchdown folder:

```powershell
.\Setup.cmd -Update
```

After the sign-in, Setup asks `What do you want to change?` and shows what is set now:

| Type | To |
|---|---|
| **1** | Turn Digital signage on a TV on or off |
| **2** | Set, change or take away an address of your own. Type `off` to take it away |
| **3** | Set or change who gets the email when Touchdown itself has a problem. Type `off` for none |
| **4** | Turn looking up apps in Intune on or off. [What that means](#look-up-apps-in-intune) |
| **Enter** | Go on. Without a choice, this is only the update |

Chose the wrong line? Choose it again, and it stays as it is. Before anything changes, Setup lists what will be different. Then answer **Y**. It builds again, so this takes 6 to 15 minutes, and Setup also makes the script for Intune again.

- **It worked when** the lines you changed come back at the end with `OK`.
- **`WARN` there:** Azure did not take that change. The reason is above it, under `Good to know`. For example, Setup turns Digital signage on a TV off again when it is not certain that all other pages are closed.

### Add the remediation

A remediation is a pair of scripts: one looks for a problem, the other repairs it. This one starts the checklist over on a computer that is stuck. Check the [license](#what-to-get-first) first.

1. In Intune, open **Devices**, **Scripts and remediations**. Choose **Create script package**.
2. Name it `Touchdown`. Choose **Next**.
3. Detection script file: `Remediation\Detect-Touchdown.ps1`. Remediation script file: `Remediation\Fix-Touchdown.ps1`.
4. Run this script using the logged-on credentials: **No**. Enforce script signature check: **No**. Run script in 64-bit PowerShell: **Yes**. Choose **Next**, and **Next** again.
5. Assign it to the same device groups as the script. Set the schedule to **Daily**. Choose **Next**, then **Create**.

**To run it on one computer now:** open **Devices**, **Windows**, and the computer. Choose **...**, **Run remediation**, pick `Touchdown`, then **Run remediation**. The computer must be online.

### Update

**Azure first, then Intune.**

1. Unpack the new ZIP into a new folder. Keep the old folder: you need it to go back.
2. In the new folder, run:

   ```powershell
   .\Setup.cmd -Update
   ```
3. Press **Enter** at `What do you want to change?`, or [choose something](#change-digital-signage-the-address-or-the-email). Read the list under `Changes`, also for costs. Then answer **Y** to `Update now?` Azure starts the new version of each app one after the other. On the small server that can take up to 10 minutes each. When something goes wrong, the whole update can take about an hour before it says so. The old version answers until then. If it says at the end that the old version still answers, wait 15 minutes and run the update again.
4. In Intune, open the script, **Properties**, and edit the script settings. Choose the new `Output\Touchdown-PlatformScript.ps1`.

Your checklist, alerts, people and records stay.

### Go back

**With TVs on the wall:** first remove them on the Digital signage page, or close the TV page with `-WallTv:$false`. A version from before the end date does not know it, so a TV would keep access for a year after it was added.

This puts the earlier code back in Azure. Run it in the **old** folder. Look in `Output\Deployed` there for the name of the folder to put back. It has the version, the date and the time:

```powershell
.\Azure\Deploy-TouchdownRelay.ps1 -TenantId 00000000-0000-0000-0000-000000000000 -SubscriptionId 00000000-0000-0000-0000-000000000000 -Package .\Output\Deployed\1.3.0_2027-01-15_142530
```

The tenant ID is on the overview page of Entra. The subscription ID is on the page of the subscription in Azure. Settings, records and alerts do not change. Put the old script back in Intune too. To undo only a change of the window, use **History** in the Configurator.

### Remove everything

1. In Intune, remove the assignment of the script. Then delete the script, and the remediation if you added it.
2. Run:

   ```powershell
   .\Setup.cmd -Remove
   ```
3. Setup shows what goes and what stays. Answer **Y** to `Is that done?` when step 1 is done.
4. It then asks you to `type the name of your company`, and shows that name at the end of the question. Type that name. It is the name of your tenant in Entra, not the one people see in the window.

**What stays:** policy records and their storage account, the mailbox with its rule in Exchange, and the logs on computers. If it says `Not everything is gone`, run it again.

## 8. When something goes wrong

**Run the check first:** `.\Setup.cmd -Check`. It finds most of these for you.

### During Setup

| What you see | Likely cause | What to do |
|---|---|---|
| `Azure: you need Owner on the subscription` | You are Contributor, or the PIM role is off | Get Owner, or switch it on. Start Setup again |
| `Entra: you need Global Administrator, or both...` | A role is missing or not switched on | The line names it. Get it, start again and sign in again |
| `Intune certificates: this computer is not in Intune...` | There is no `intune-ca.pem` in the folder | See [the Intune certificates](#the-intune-certificates) |
| `A policy of your company in Azure does not allow this` | An Azure Policy blocks a region or a setting | Give `Output\Touchdown-build.txt` to your Azure team |
| `Azure has no room for this in your subscription and region` | No quota for App Service | In the Azure portal, open **Quotas**, **App Service**, and ask for more. Then start again |
| `Your account is not allowed to do this` | The PIM role ran out | Switch it on again and start Setup again |

### Pages

| What you see | Likely cause | What to do |
|---|---|---|
| The pages do not open right after the build | New rights in Azure need time | Wait 10 minutes |
| Microsoft says you have no access to the app | You are missing in Entra | [Add people](#add-people), the part in Entra |
| `You are not on the list of people who can open this` | You are missing in the Configurator | [Add people](#add-people), the part in the Configurator |
| `Touchdown may not read your apps yet` | Looking up apps is off, or Azure has not passed the right on yet | [Turn it on](#look-up-apps-in-intune), or wait some hours. Typing an app in works |
| `Nobody can open this page yet, because Touchdown has no admin` | The list is empty | Run the command below this table |

```powershell
.\Azure\Set-TouchdownAdmin.ps1 -StorageName touchdownrecab12cd34
```

It makes you an admin. The storage account is the one in `rg-touchdown` that starts with `touchdownrec`.

### Computers

To read a log on a computer, open it as an administrator. All of them are in `C:\ProgramData\Touchdown\Logs`.

#### No window

Wait 15 minutes at the desktop first. Then open a command prompt on that computer. If it is still in Windows setup, press **Shift+F10** for that. Run:

```text
reg query HKLM\SOFTWARE\Touchdown
```

| What it says | Likely cause | What to do |
|---|---|---|
| It cannot find the key | Intune has not run the script yet | Check that the computer is in the device group. Restart it: Intune looks for scripts after every restart. Still nothing after an hour? Open the script in Intune and look at its device status |
| `Status` is `skipped` | The computer was already in use | That is right. To test, [erase it first](#to-test-again-on-the-same-computer) |
| `Status` is `Installed` | Touchdown is there, but the window did not open | Restart and sign in again. Then look in `Touchdown.log` |
| `Status` is `completed` | It is finished already | Nothing |

#### Other problems

| What you see | Likely cause | What to do |
|---|---|---|
| A window, but nothing on Live. `touchdown-audit.jsonl` has `send-delayed` **without** a code | The network or web filter stops it | Allow the relay address |
| The same, with `HTTP 403` | The certificate was refused | Turn off SSL inspection for the relay. Then look at the note on Live |
| Live says reports were refused, unknown issuer | The relay does not know this certificate | Run `Export-IntuneCa.ps1` on **that** computer, copy the file to the Touchdown folder and run `.\Setup.cmd -Update` |
| Live says reports were refused, not in your Intune | It is a few minutes old, or it is not yours | Wait a few minutes. Then look for it in Intune |
| A step never turns green | The app is not assigned, or its name is not exact | Check both. See [Add an app](#add-an-app) |
| The OneDrive step turns red | Folders are not backed up | See [5.1](#51-make-the-checklist-fit) |
| One computer is stuck | Many causes | [Run the remediation](#add-the-remediation) on it |

**Never turn off "client certificate required" on the relay app.** It is what keeps strangers out.

### The relay was away for some minutes

Azure sometimes moves Touchdown to another server by itself. The relay and the pages are then away until they started again, mostly 1 to 4 minutes. You do not have to do anything:

- People go on with their setup. The checklist works without the relay.
- Computers keep their reports and send them again, at least every 5 minutes.
- Live stands still, and alerts come late. They are not lost.

`.\Setup.cmd -Check` warns when Azure broke off a start in the last 7 days. If that keeps happening, choose a larger size for `touchdown-plan` in the Azure portal, under **Scale up**. **B2** has two processors and costs about twice as much as B1. An update keeps the size you chose.

### Alerts

| What you see | Likely cause | What to do |
|---|---|---|
| `That is the address of the channel, not a webhook link` | The wrong link was copied | Make it with Workflows, see [3.7](#37-connect-teams) |
| `Microsoft has stopped this older kind of Teams link` | It is an old connector | Make a new one with Workflows |
| No alert comes | The place does not get that alert, or its link stopped working | In the **Configurator**, **Alerts**, look at its choices and send a test |
| Live says alerts were dropped | Teams, Slack or email gave no clear answer 3 times, or the place has no good link | Look in the channel first, because it can be there. Then send a test |
| Alerts come late | Teams, Slack or email was down or busy, or the relay was away | Nothing. Alerts wait for up to 6 days and then go out by themselves |
| Live says alerts could not be sent | The link was refused 8 times. They are kept for up to 7 days | Repair the link. Look at them with `.\Azure\Restore-TouchdownQueue.ps1`, then send them with `-Restore` |
| No email on the first day | Exchange needs up to 2 hours | Wait, then send a test |

More is in [troubleshooting](ARCHITECTURE.md#10-troubleshooting). For your security team: the short [IT Security review](IT-SECURITY-REVIEW.md), and the full [security architecture](SECURITY-ARCHITECTURE.md).

## 9. Checklist to print

**Before**

- [ ] Owner in Azure
- [ ] Global Administrator, or the two other roles, in Entra
- [ ] The roles are switched on, if you use PIM
- [ ] The right to add a script in Intune
- [ ] PowerShell 7.5 or newer
- [ ] My computer is in Intune, or `intune-ca.pem` is next to `Setup.cmd`
- [ ] ZIP unblocked and unpacked into a new folder
- [ ] A test computer I may erase, registered in Autopilot, with a profile and an Enrollment Status Page
- [ ] A device group with that computer, and a test person with licenses
- [ ] Network team knows that a request is coming

**Setup**

- [ ] `Setup.cmd` started, right account and company
- [ ] Region checked. It cannot be moved later
- [ ] Decided: an email when Touchdown itself has a problem, and a TV on the wall
- [ ] Relay address sent to the network team: ______________________
- [ ] Plan read, `Build it now?` answered with Y, six times `done`
- [ ] Test message arrived in Teams
- [ ] Addresses of Live and the Configurator kept: ______________________

**Intune**

- [ ] Every app on the checklist is assigned, or will be taken off
- [ ] `Touchdown-PlatformScript.ps1` added
- [ ] Logged on credentials **No**, signature check **No**, 64 bit **Yes**
- [ ] Assigned to the test **device** group only
- [ ] Pre-provisioning allowed in the Autopilot profile, and **Profile status** is **Assigned**

**First test**

- [ ] OneDrive step and apps fit our company, and published
- [ ] Network team says SSL inspection is off for the relay
- [ ] Network page: **Next**. Sign-in page: no sign-in, Windows key five times
- [ ] **Autopilot enrollment started** arrived, and the computer is on Live
- [ ] Green screen, **Pre-provisioning completed** arrived
- [ ] Reseal pressed, then a wait of 90 minutes
- [ ] Switched on, **Setup resumed** arrived
- [ ] Person signed in, window opened, all steps green
- [ ] Window closed, **Ready to work** arrived
- [ ] `.\Setup.cmd -Check` has no `FAIL`

**Going live**

- [ ] A second admin added, in the Configurator **and** in Entra
- [ ] Staff told about the approximate location, or it is off
- [ ] Production tenant: second new folder, certificates from production
- [ ] Signed script, or signature check left on **No**
- [ ] IT staff, then a small group, then everyone
- [ ] Licenses checked, remediation added
- [ ] This version's folder kept, to go back
