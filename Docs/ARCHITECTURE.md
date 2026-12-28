# Touchdown architecture

This describes Touchdown **as it works today**, traced from the code in the `Touchdown` folder on 26 December 2026. The last package built there was version 1.0.12. Planned changes are not described here, except in [Coming next](#coming-next-not-built).

File paths are relative to the project folder. Names in `<angle brackets>` stand for values that differ per deployment.

**Contents**

1. [Overview for everyone](#1-overview-for-everyone)
2. [The parts](#2-the-parts)
3. [One computer from start to finish](#3-one-computer-from-start-to-finish)
4. [On the computer](#4-on-the-computer)
5. [From the computer to Azure](#5-from-the-computer-to-azure)
6. [In Azure](#6-in-azure)
7. [The live page](#7-the-live-page)
8. [Who can access what](#8-who-can-access-what)
9. [What happens when a part fails](#9-what-happens-when-a-part-fails)
10. [Troubleshooting](#10-troubleshooting)
11. [The separate Intune scripts](#11-the-separate-intune-scripts)
12. [Build, test and lab tools](#12-build-test-and-lab-tools)
13. [Coming next (not built)](#coming-next-not-built)

---

## 1. Overview for everyone

When someone gets a new work computer, Windows sets it up over the internet and installs their apps. That can take a while, and it is hard to tell what is finished.

**For the person,** Touchdown shows a small checklist window at the desktop. Each item turns green when it is done. Some items need the person, such as signing in to OneDrive, and have a button. At the end they can be asked to open a policy and tick a box to agree.

**For IT,** a web page shows every setup from the last 7 days and refreshes every 3 seconds. Teams or Slack can get a message when a setup starts, finishes, takes too long or fails, and when a policy is accepted. A searchable history is kept for a year by default.

There are four parts:

| Part | What it does |
|---|---|
| The window | Shows the checklist to the person and checks each item. |
| The sender | Works in the background on the same computer. Keeps a log and sends news to Azure. |
| The relay | A small service in your Azure. Checks that the computer is yours, then passes the news on. |
| The live page | The web page IT looks at. Only people you add can open it. |

Things worth knowing:

- **It only runs on new computers**, unless that rule is turned off.
- **It keeps working offline.** News is saved on the computer and sent later.
- **There are no passwords or channel addresses on the computer.** It proves who it is with the certificate Intune gave it.
- **It cleans up after itself.** When the first person is done, only the logs and a small registry note stay in the shared locations.
- **It is a setup record, not a security control.** Someone determined could fake a green tick, or a policy tick, on their own computer.

---

## 2. The parts

```mermaid
flowchart LR
    subgraph PC["New Windows computer"]
        W["Window<br/>runs as the person"]
        D["Drop folder"]
        S["Sender<br/>runs as SYSTEM"]
        L["Logs folder"]
        Q["Private folder<br/>unsent reports"]
        W -->|notes| D
        D --> S
        S --> L
        S <--> Q
    end
    subgraph AZ["Your Azure"]
        R["Relay app"]
        T["Runs table"]
        QH["History queue"]
        QN["Notify queue"]
        LA["Log Analytics"]
        KV["Key Vault<br/>channel addresses"]
        LV["Live page app"]
        R --> T
        R --> QH
        R --> QN
        QH -->|History function| LA
        QN -->|Notify function| CH
        KV --> R
        T --> LV
    end
    INT["Intune"] -->|installs| PC
    S -->|HTTPS and device certificate| R
    R -->|is this device ours?| INT
    CH["Teams or Slack"]
    IT["IT staff"] -->|Microsoft sign-in| LV
```

The history and notify functions are part of the relay app. They are drawn on the arrows to keep the picture simple.

| Folder | What is in it |
|---|---|
| `Client` | Everything that runs on the computer |
| `Relay` | The relay app: `Events`, `History`, `Notify`, and the shared code in `Relay\Modules\Touchdown.Relay` |
| `LiveView` | The live page app: `Page` (the web page) and `Live` (its data) |
| `Azure` | The Azure template and the setup scripts |
| `Intune` | Separate scripts that go well with Touchdown |
| `Remediation` | An Intune remediation that finds and restarts stuck setups |
| `Lib`, `Dev`, `Tests`, `Lab` | Build helpers, local tools, tests and test machines |
| `touchdown.json` | The checklist. `touchdown.test.json` is the one for the test tenant |
| `touchdown.schema.json` | The rules a checklist must follow |

---

## 3. One computer from start to finish

```mermaid
sequenceDiagram
    autonumber
    participant I as Intune
    participant S as Sender (SYSTEM)
    participant W as Window (person)
    participant R as Relay
    participant T as IT (page and channels)

    I->>S: Platform script installs Touchdown during device setup
    S->>R: setup: installed and reporting
    R->>T: Page shows "Device setup"
    loop While apps install
        S->>R: Apps found, Intune and Windows news
    end
    Note over W: The person signs in
    S->>W: Starts the window task
    W->>S: started (through the drop folder)
    S->>R: started
    R->>T: "Touchdown: Started" message
    Note over W: Stays hidden until the desktop is showing
    loop Until every required item is done
        W->>S: What changed
        S->>R: What changed
    end
    W->>S: completed
    S->>R: completed
    R->>T: "Touchdown: Finished" message
    W->>S: policy opened, box ticked, accepted, done
    S->>R: accepted, done
    R->>T: "Touchdown: Policy accepted" message
    S->>S: Everything is sent: remove all but the logs
```

A setup is called a **run** and has its own ID. The run begins when Touchdown is installed. The first person to sign in takes over that same run, so the total time on the page includes device setup.

If nobody signs in for 48 hours (`giveUpHours`), the sender stops reporting the waiting computer but stays ready. If somebody did sign in and it still is not finished 48 hours later, the run is marked failed.

---

## 4. On the computer

### 4.1 How it gets there

`Build-TouchdownPackage.ps1` makes two files that install the same thing:

| File | How Intune uses it |
|---|---|
| `Output\Touchdown-PlatformScript.ps1` | A platform script. Intune runs these before apps, so Touchdown lands early and can report on device setup. |
| `Output\Touchdown.intunewin` | A normal Windows app (Win32). Intune sees it as installed when `Version` in the registry is high enough. |

The platform script must be set to run as SYSTEM, in 64-bit PowerShell, with the signature check off. The build only uploads the app. The platform script is added to Intune by hand. Steps (`New-TdPlatformScript` in `Lib\Touchdown.Build.ps1`):

1. The whole package is inside the script as text. The script checks its SHA-256 fingerprint. This catches damage, but not tampering, because the fingerprint sits in the same file.
2. It unpacks into a new folder under `C:\Windows\Temp` that only SYSTEM and administrators can open.
3. It runs `Install-Touchdown.ps1`, then deletes the folder.

### 4.2 What the installer does

`Client\Install-Touchdown.ps1`, in order:

1. Switches to 64-bit PowerShell if needed.
2. If the first person already finished, it only updates the version number and stops.
3. Checks that the computer is new. New means nobody has signed in yet, or the first person did so less than 24 hours ago. The accounts Windows uses during setup and the built-in Administrator do not count. A computer that is not new gets `Status = skipped` and nothing else.
4. Protects against a planted folder. A link is removed. A folder with an untrusted owner is renamed to `Touchdown.untrusted-<time>`.
5. Creates each folder together with its permissions, so nobody can get in between, and copies the files. An update keeps runs, logs and unsent reports. A folder or file inside `Private` or `Logs` that someone else made is moved to `Touchdown.untrusted-<time>`. Logs that an older version left readable are closed off, also when setup was finished before.
6. Adds the event log source and the two scheduled tasks, and starts both.
7. Writes `Version` last, because that is what tells Intune the install worked.

Other modes: `-Uninstall` removes everything including logs, `-Cleanup` is what the sender runs at the end, and `-AnyDevice` skips the new-computer rule for testing.

### 4.3 Scheduled tasks

| Task | Runs as | Starts | Runs |
|---|---|---|---|
| `\Touchdown\Touchdown Window` | The person signing in, without admin rights (the Users group) | At sign-in. The sender also starts it when it sees a new sign-in or desktop. | `Start-Touchdown.ps1` |
| `\Touchdown\Touchdown Sender` | SYSTEM | At startup, at sign-in and every 15 minutes. Only one copy at a time. | `Send-Touchdown.ps1` |

If the scripts are signed, the tasks use the `AllSigned` policy, so Windows refuses changed files. If not, they use `RemoteSigned`.

The separate scripts in [section 11](#11-the-separate-intune-scripts) add two more tasks.

### 4.4 The window

`Client\Start-Touchdown.ps1` runs it, `Touchdown.Window.ps1` and `Touchdown.xaml` draw it, and `Touchdown.Checks.ps1` does the checks.

- It stops at once for the temporary accounts Windows uses during setup, and if it is already open.
- It stays hidden until the desktop is showing and the Windows setup screens are gone. It can also wait for one program (`waitForProcess`), but only for `openAnywayMinutes`.
- Checks run every `checkSeconds` (5 by default) on their own thread, so the window does not freeze.
- An item can check for a running program, a service, a Store app, an installed app, an MSI, a file, a registry value, OneDrive sign-in, or the result of a script.
- An item past its `timeoutMinutes` turns red, but can still go green. If everything left is red, the window says some apps did not finish and offers a ticket button.
- The policy box only turns on after the policy link was opened. Agreeing counts when the person ticks the box and clicks Close.
- Closing early is fine. It comes back at the next sign-in.

The details on the left of the window (model, memory, network name and so on) are not sent by the window. "Copy details" puts them on the clipboard.

### 4.5 The sender

`Client\Send-Touchdown.ps1` repeats about every 3 seconds:

1. Starts the window if someone just signed in, plus any tasks named in `startTasks`.
2. Reads new notes from the drop folder.
3. Every 5 seconds, looks at Windows and Intune for news (`Touchdown.SetupLog.ps1`).
4. Gives up on runs that are too old.
5. Sends what is waiting. While a run is active, or finished but the policy is not answered, it also says "still here" every 2 minutes.
6. When the first person is done, writes the result to the registry and cleans up.

With nothing to do for 10 minutes it stops. The task starts it again.

**What the detailed log reads:** Intune's own log files, the setup screen status and app states in the registry, Windows event logs, installed programs, and the computer's health every 30 seconds until setup is finished. From an install command it sends only the program or package file name and the names of switches and properties. Every value becomes `***`. **Left out on purpose:** what scripts print, values in command lines, location, internet address, Wi-Fi and VPN names, and names of local accounts.

**When it cleans up:** with `runFor` set to `firstUser`, after the window was closed on the finish screen, the policy was accepted (if there is one), and everything was sent. A failed run is cleaned up once it is sent. Seven days after the result it cleans up regardless, **even if the policy was never accepted**. With `everyUser` it stays installed.

### 4.6 Every file and registry location

"Users" means everyone who can sign in to the computer. SYSTEM and administrators have full access to everything in this table.

**Touchdown itself**

| Location | What it is | Users can | After cleanup |
|---|---|---|---|
| `C:\ProgramData\Touchdown` | Program files, `touchdown.json`, and optional `logo.png` and `Checks` | Read | Removed |
| `C:\ProgramData\Touchdown\Drop` | Notes from the window | Add files, not list them | Removed |
| `C:\ProgramData\Touchdown\Private\Queue\<run>` | Reports not sent yet, one file each | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\Runs\<run>.json` | Progress of each run | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\setup-reported` | Remembers that this computer was already reported | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\policies.json` | The policies of the checklists used so far, to check what an answer says it was about | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\said.json` | What the detailed log has said, so it does not repeat itself | Nothing | Removed |
| `C:\ProgramData\Touchdown\Logs\Touchdown.log` | Log for people. Opens in CMTrace. Older part: `Touchdown.lo_` | Nothing | Kept |
| `C:\ProgramData\Touchdown\Logs\touchdown-audit.jsonl` | Audit log, one line per action. Older part: `touchdown-audit.old.jsonl` | Nothing | Kept |
| `C:\ProgramData\Touchdown\Logs\Touchdown-Certificate-<serial>.html` | A page showing the result | Nothing | Kept |
| `C:\ProgramData\Touchdown\Logs\sender-error.txt` | The last crash of the sender, if any | Nothing | Kept |
| `C:\ProgramData\Touchdown.untrusted-<time>` | A folder that was there before Touchdown and was not trusted | Unchanged | Kept |
| `%LOCALAPPDATA%\Touchdown\state.json` | This person's progress | Change their own | Kept |
| `%LOCALAPPDATA%\Touchdown\error.txt` | The last crash of the window, if any | Change their own | Kept |
| `C:\Windows\Temp\Touchdown-<id>` | Unpacked files while the platform script runs | Nothing | Removed right after install |
| `HKLM\SOFTWARE\Touchdown` | `Version`, `Status`, `NewDevice`, `InstalledUtc`, `FinishedUtc`, `User`, `ResetToken` | Read | Kept |
| Event Viewer, Application log, source `Touchdown` | 1000 started, 1001 complete, 1002 taking too long, 1003 incomplete | Windows' normal rules | Kept |
| `Cert:\LocalMachine\My` | The device certificate. Intune puts it there; Touchdown only uses it | Cannot use its key | Untouched |

`Status` is `Installed`, `completed`, `failed` or `skipped`. The two logs start a new file at 5 MB and keep one older one. Touchdown does not encrypt its own files; that is left to disk encryption such as BitLocker.

**The separate Intune scripts**

| Location | Belongs to |
|---|---|
| `C:\Program Files\AutopilotDND` (`Disable-DND-Once.ps1`, `Dnd.dll`) | Do Not Disturb |
| `%LOCALAPPDATA%\AutopilotDND` (log and lock file) | Do Not Disturb |
| `HKCU\Software\AutopilotDND` | Do Not Disturb, progress per person |
| `C:\Program Files\CompanyPortalLauncher\LaunchCompanyPortal.ps1` | Company Portal opener |
| `C:\ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp\LaunchCompanyPortal.lnk` | Company Portal opener |
| `HKCU\Software\CompanyPortalLauncher` | Company Portal opener, "already opened" mark |
| `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize` | Startup delay |
| `C:\Program Files\CompanyPortalShortcut` and `Company Portal.lnk` on the shared desktop | Company Portal shortcut |
| `C:\Program Files\IntuneSync` and `Sync with Intune.lnk` on the shared desktop | Sync shortcut |
| `HKLM\SOFTWARE\IntuneSyncShortcut` | Sync shortcut, version |

---

## 5. From the computer to Azure

### 5.1 From the window to the sender

1. The window writes one small JSON file per event into `Drop` (`Write-TdDrop`).
2. The sender reads up to 200 at a time for each person, oldest first (`Read-TdDrop`). Links and files over 16 KB are deleted.
3. The person is taken from **who owns the file**, not from what the file says. Windows can give an administrator's file to the Administrators group. Then it only counts for a person when it is their own run, or when they are the only one signed in.
4. Only known event types and checklist items are accepted, and long text is cut. A bad note is deleted, and the audit log says `ignored`.
5. A note for a run that belongs to someone else is ignored.
6. For a policy answer, the name, mode and wording must fit a checklist this computer has used (`Confirm-TdPolicy`). If they do not, the name starts with "Not confirmed:" and what the window said is kept.
7. The event gets a number and is saved in `Private\Queue` and in the logs (`Add-TdEvent`).

A run holds up to 2,000 events. Detailed log lines stop at 1,900, so they cannot push out the checklist. There is no limit on how many runs one person can create.

### 5.2 From the sender to the relay

`Send-TdQueue` posts up to 25 events at a time to `https://<relay>/events`, with the device certificate. The report also has the run ID, start time, user name, computer name, serial number, Windows build, Touchdown version and list of items.

| Answer | What the sender does |
|---|---|
| Success | Deletes the sent files |
| `400`, not readable | Sends them one by one. Deletes the bad ones and writes `refused` in the audit log. A policy answer is never deleted: it is set aside, the rest goes on, and it is tried again right away, then after 5 minutes, up to an hour apart. |
| A redirect | Never followed. Tried again like no answer. |
| Anything else, or no answer | Keeps them. Waits 5 seconds, then doubles the wait each time, up to 5 minutes. New notes from the window are tried at once. |

### 5.3 How the relay checks the computer

Azure requires a client certificate on the relay, but does not check who issued it. `Invoke-TdIngest` in `Relay\Modules\Touchdown.Relay\Touchdown.Relay.psm1` does that:

1. **Issued by Intune?** The certificate must be in date, meant for signing in, and lead back to a saved Intune root certificate. With no saved certificates, everyone is refused.
2. **Names a device?** The name on it must be an Intune device ID.
3. **Is it ours?** The relay looks that ID up in your Intune. The answer is remembered for 10 minutes, so a device removed from Intune can still report for that long.
4. **Is the report well formed?** Size, number of items and events, types and times are checked, and text is cleaned.

Steps 1 to 3 failing gives `403`. Step 4 failing gives `400`. If Intune or storage cannot be reached, the answer is `503` and the computer tries again.

Certificate revocation lists are not checked. The Intune lookup does that job.

**What is proven, and what is not.** The device ID is proven. The computer name and serial number come from Intune when Intune has them. **The user name, event times and results come from the computer.** A normal user cannot report as someone else, but a local administrator could. The relay does not compare the user name with Intune's.

### 5.4 Trust boundaries

```mermaid
flowchart TB
    subgraph U["Not trusted: the person's session"]
        W["Window and its checks"]
    end
    subgraph SY["Trusted on this computer: SYSTEM"]
        S["Sender, Private folder, device certificate key"]
    end
    subgraph NET["Not trusted: the network"]
        N["HTTPS"]
    end
    subgraph AZ["Trusted: your Azure"]
        G["Relay checks the certificate and Intune"]
        ST["Storage, Log Analytics, Key Vault"]
        P["Live page"]
        G --> ST
        ST --> P
    end
    B["IT person's browser"]
    C["Teams or Slack"]
    W -->|"Boundary 1: drop folder. File owner checked, content checked"| S
    S -->|"Boundary 2: device certificate"| N
    N --> G
    B -->|"Boundary 3: Microsoft sign-in, only people you add"| P
    G -->|"Boundary 4: text from devices is made safe before posting"| C
```

A local administrator controls everything on their own computer, so boundary 1 does not hold against them.

---

## 6. In Azure

`Azure\Deploy-TouchdownRelay.ps1` builds everything from `Azure\azuredeploy.json`, creates the sign-in for the live page, gives the relay read access to Intune devices, and uploads the code. `<suffix>` is 8 characters worked out from the subscription and resource group.

### 6.1 What the relay does with a report

1. Compares it with the saved run and keeps only events with a new number.
2. Puts the new events in the history queue.
3. Puts one message per matching channel in the notify queue. `started` goes out with the first `setup` event, during Autopilot (or at the desktop when there was none). `completed` goes out with `done`, when the person finishes or closes the window. `overdue`, `failed`, `accepted` and `declined` go out right away.
4. Saves the run in the `Runs` table, **last**.

Because the table is saved last, a crash halfway can repeat something but should not lose it.

- **History function** (`Relay\History`) writes the events to Log Analytics.
- **Notify function** (`Relay\Notify`) reads the channel address from Key Vault, posts the message, and records that it was sent.

Every message has a title, one or two short lines (the computer, and how long it took), and groups of rows. `completed` has Details, Enrollment Actions (each check, the other apps, and the scripts), Policy and Security (TPM, Secure Boot, BitLocker). `overdue` and `failed` start with what is still open or went wrong. `accepted` and `declined` start with the policy. `completed` never says why or how often a policy was declined. A channel without technical details gets no model, serial, Windows version, other apps, scripts, errors or security, and no button to Intune. Teams, Slack and email all show the same groups.

Channels sign up for `started`, `completed` or `failed`. `overdue` goes to `failed` channels, and `accepted` goes to `completed` channels. The channel list is remembered for 5 minutes.

### 6.2 Every Azure resource

| Resource | Name | Purpose |
|---|---|---|
| Resource group | `rg-touchdown` by default | Holds everything below |
| Storage account | `touchdown<suffix>` | Live status and queues. Also used by the two apps to run. Storage keys and public blobs are off. |
| Table | `Runs` | One row per run: current state plus recent log lines. Nothing deletes old rows. |
| Queue | `touchdown-history` | Events waiting for Log Analytics |
| Queue | `touchdown-notify` | Messages waiting for Teams or Slack |
| Queues | `touchdown-history-poison`, `touchdown-notify-poison` | Made by Azure when something fails 8 times |
| Log Analytics workspace | `touchdown-logs` | History and app logs. App logs are kept 30 days. |
| Log Analytics table | `TouchdownEvents_CL` | Every event. Kept 365 days by default. |
| Data collection rule | `touchdown-events` | The way in to that table |
| Key Vault | `touchdown-<suffix>` | Secrets. Deleted ones can be brought back for 30 days. |
| Secret | `touchdown-webhooks` | The channel list with addresses. Made by `Azure\Set-TouchdownWebhook.ps1`. |
| App Service plan | `touchdown-plan` | The Linux server both apps share. Basic (B1) by default. |
| Function app | `touchdown-relay-<suffix>` | The relay. Client certificate required. |
| Function app | `touchdown-live-<suffix>` | The live page. Microsoft sign-in required. |
| Sign-in settings | On the live page app | Sends people to Microsoft sign-in |
| Publishing policies | On both apps | Turn off user name and password uploads |
| Diagnostic settings | `to-logs`, on both apps | Send app logs to `touchdown-logs` |
| Role assignments | Eight | The access listed in [section 8](#8-who-can-access-what) |

In Microsoft Entra, not in the resource group:

| Object | Purpose |
|---|---|
| App registration `Touchdown live view` | Sign-in for the live page. Your company only. It has no secret. |
| Its enterprise application | The list of people who can open the page |
| Two managed identities | How the apps sign in to other services without passwords |
| Graph permission `DeviceManagementManagedDevices.Read.All`, on the relay's identity | Lets the relay look up devices in Intune |

### 6.3 Encryption

- **On the way:** HTTPS only, TLS 1.2 or newer, on both apps and storage.
- **Stored:** Azure's standard encryption with Microsoft's keys. The template does not set up your own keys.
- **Network:** The template does not limit access by network. Access depends on sign-in and roles.

### 6.4 What information is kept

User sign-in name, computer name, serial number, make and model, Windows version, installed programs, app and script results, health readings, policy clicks and times. It is stored in the `Runs` table, in Log Analytics and in the logs on the computer. Queues hold it briefly, and Teams or Slack get part of it.

---

## 7. The live page

**Signing in.** Azure handles Microsoft sign-in before any Touchdown code runs. Only people assigned to the `Touchdown live view` enterprise application get in. The person who ran the setup is added first. As a second check, `LiveView\Live\run.ps1` returns nothing if sign-in is switched off or the sign-in header is missing. Everyone who can open the page sees every computer; there are no levels.

**Getting data.**

1. `/board` returns the page, one file: `LiveView\Page\index.html`.
2. The page asks `/live` for data every 3 seconds, or every 30 seconds when its tab is in the background.
3. `/live` reads the `Runs` table with the app's own identity, which can read tables but not change them. It returns runs that **started** in the last 7 days.
4. Log lines are only sent for the run that is open, up to 600. "Download log" gets every line the table still has, in CMTrace format.

The table keeps up to 1,000 lines each for device setup and the desktop, and fewer if the lines are long. Log Analytics has the full history.

**What the states mean**

| On the page | Meaning |
|---|---|
| Device setup | Installed, nobody at the checklist yet |
| Setting up | The person has the checklist |
| Gone quiet | No news for more than 10 minutes. The page works this out itself. |
| Window closed | The person closed it before the end |
| Taking too long | Past `overdueMinutes`, 120 by default |
| Finished | Every required item is done. The policy may still be open. |
| Not finished | Gave up after `giveUpHours`, 48 by default |

---

## 8. Who can access what

| Who | Can | Cannot |
|---|---|---|
| Person on the computer | See the window, add notes to `Drop` | List `Drop`, open `Private` or the logs, use the certificate |
| Administrator on the computer | Everything on that computer, including faking reports from it | Report as another device |
| The sender (SYSTEM) | Everything on that computer | Read anything from Azure. It only sends. |
| Relay identity | Blobs, queues and tables in the storage account; read secrets; send to Log Analytics; read Intune devices; send email from the one alert mailbox, if you set that up | Change anything in Intune, send from any other mailbox |
| Live page identity | Read tables; blobs in the storage account, which the app needs to run | Queues, Key Vault, Intune, changing tables |
| People assigned to the live page | See all runs from the last 7 days and download logs | Change anything. The page has no actions. |
| The person who ran the setup | Read and change secrets in Key Vault, open the live page | |
| Others with rights in the subscription | Whatever their Azure role allows, including the history | |
| Teams or Slack channel members | See the messages in their channel | |

Access to Log Analytics is not set by the template. It follows your normal Azure roles.

---

## 9. What happens when a part fails

| What fails | What happens | What is lost |
|---|---|---|
| **On the computer** | | |
| The platform script or installer | It reports an error and a code other than 0. Intune decides whether to try again. | No Touchdown until it works |
| One check | That item stays open and is checked again | Nothing |
| The window crashes | `error.txt` is written. It returns at the next sign-in with progress kept. | Nothing |
| The sender crashes | `sender-error.txt` is written. The task starts it again within 15 minutes. | Usually nothing |
| The computer restarts | Both tasks start again and the same run carries on | Nothing |
| An app never installs | The item turns red, then an "overdue" message, then "failed" after 48 hours | Nothing |
| **On the way** | | |
| No network, or a proxy that inspects traffic | Reports wait on the computer. The audit log says `send-delayed`. | Nothing for 7 days after the result. Then it cleans up, and the local log is the only record. |
| Offline for 48 hours with nobody signed in | The waiting run is dropped | Its unsent reports never reach Azure. The local logs still have them. |
| The certificate is missing or refused | `403`. It keeps trying. | Same as no network |
| **In Azure** | | |
| Intune lookup or storage is down | `503`. Computers keep their reports and try again. | Nothing. Some events may appear twice in the history. |
| Key Vault is down | Reports that need a channel message get `503` once the 5-minute memory runs out | Nothing, but each try can add the same history lines again |
| Log Analytics is down | Tried 8 times, then moved to `touchdown-history-poison` | Not in the history until someone puts it back |
| Teams or Slack is down | Tried 8 times, then moved to `touchdown-notify-poison` | That message |
| A channel was removed | Its waiting messages are dropped, with a warning in the app log | Those messages |
| The live page is down | Nothing else is affected | Nothing |

### Known weak points

These are in the current code:

- **Long logs can block channel messages.** Each message in the notify queue carries the run's whole recent log. In a local test it passed the 64 KB an Azure queue allows somewhere between 150 and 200 log lines. Azure should then refuse it, the computer gets `503` and keeps retrying, and the page stops updating for that run. This only affects setups with a channel. See `Invoke-TdIngest` in the relay module.
- **Restarting a stuck computer can lose unsent reports.** `Remediation\Fix-Touchdown.ps1` deletes the runs but not their waiting reports. The sender then throws those away. The local logs still have them.
- **The remediation cannot reinstall a platform script.** After cleanup it clears the version so Intune installs Touchdown again. That works for the Windows app. Intune does not normally run a platform script again once it has succeeded.
- **One person can create many runs.** A user could write notes that start run after run, each with its own channel message. Neither the sender nor the relay limits this.

---

## 10. Troubleshooting

Start with `C:\ProgramData\Touchdown\Logs\Touchdown.log`. CMTrace shows problems in color.

| What you see | Look at | Likely reason and what to do |
|---|---|---|
| No window, and no `C:\ProgramData\Touchdown` | `Status` in `HKLM\SOFTWARE\Touchdown` | `skipped`: the computer was already in use. To test anyway, run `Install-Touchdown.ps1 -AnyDevice`. No key at all: Intune has not installed it. Check the assignment. |
| Installed, but no window | `%LOCALAPPDATA%\Touchdown\error.txt`, and both tasks under `\Touchdown\` | The setup screens may still be up, or it is waiting for `waitForProcess`. If the tasks are missing, install again. |
| The window never finishes | The item that is still open | The item is `required` but not assigned to this computer, or its name in the checklist does not match the installed app |
| The computer is not on the live page | `touchdown-audit.jsonl`: look for `send-delayed` | See the next three rows. If the audit log says `sent`, check that the run started within 7 days. |
| `send-delayed` with `HTTP 403` | `touchdown-logs`, table `FunctionAppLogs`, search "Refused" | It gives the reason. For an unknown issuer, run `Azure\Export-IntuneCa.ps1` on that computer, add the result to `intune-ca.pem` and deploy again. For "not in this tenant's Intune", check that the device is enrolled there. |
| `send-delayed` with another message | Network and proxy | Turn off SSL inspection for the relay address. If `hasCertificate` is `false`, Intune enrollment is not finished. |
| `send-delayed` with `HTTP 503` | `FunctionAppLogs`, search "Report failed" | The relay could not reach Intune, storage or Key Vault. It can also be the long-log problem in [Known weak points](#known-weak-points). |
| The page says "Gone quiet" | Is the computer on and online? | It is off, asleep, offline or was reset |
| No alerts | `Add-TouchdownAlerts.ps1`, and pick the test | If the test works, check which events the channel gets, then look in `touchdown-notify-poison` |
| Events missing from the history | `touchdown-history-poison` | Log Analytics refused them or was unavailable. New events can also take a few minutes to show. |
| Someone cannot open the live page | Enterprise application `Touchdown live view`, Users and groups | Add them there |
| One computer is stuck | Run the remediation on it from Intune | The checklist starts over. Save the logs first if you need unsent reports. |
| Do Not Disturb stays on | `%LOCALAPPDATA%\AutopilotDND\Disable-DND-Once.log` | The log has each try. It stops after 3 sign-ins. |

Ready-made history searches are in `Azure\queries.kql`.

**Never turn off "client certificate required" on the relay.** Without it, a caller could fake the certificate.

**How the remediation decides.** `Remediation\Detect-Touchdown.ps1` calls a computer stuck if the run failed, a task is missing, or it is not finished 4 hours after that person signed in. A computer waiting for its first sign-in is not stuck, and nothing happens while something moved in a person's setup in the last hour. The fix script checks the same again. It also uses nothing from the Touchdown folder unless SYSTEM or an administrator made it.

---

## 11. The separate Intune scripts

Touchdown works without these. Each is added to Intune on its own.

| Script | Runs as | What it does |
|---|---|---|
| `Intune\DoNotDisturb\Disable-DND-Once.ps1` | Installs as SYSTEM, works as the person | Adds the task `\Autopilot - Disable Do Not Disturb Once`. At sign-in it turns Do Not Disturb off, and checks until 2 minutes after the desktop shows. Then it leaves the person's choice alone. Its own notes call it experimental. |
| `Intune\Open-CompanyPortal.ps1` | Installs as SYSTEM, works as the person | Adds a startup shortcut that opens Company Portal once per person. It tries for up to 15 minutes, then again at the next sign-in. |
| `Intune\Remove-StartupDelay.ps1` | The person | Removes the wait Windows adds before startup programs |
| `Intune\Add-CompanyPortalShortcut.ps1` | SYSTEM | Puts Company Portal on everyone's desktop |
| `Intune\SyncShortcut` | Installs as SYSTEM | Puts "Sync with Intune" on everyone's desktop. It starts the task `\Intune Sync Now`, which runs as SYSTEM. Users can start that task but not change it. |

**How they connect to Touchdown**

- `startTasks` in the checklist names tasks the sender starts at sign-in. The test checklist uses it for Do Not Disturb, because Windows can hold back sign-in tasks for minutes.
- The detailed log reads the Do Not Disturb result from the registry, so it shows on the live page.
- An item with `autoOpen` makes Touchdown open a Store app itself. The test checklist does this for Company Portal.

---

## 12. Build, test and lab tools

| Tool | What it does |
|---|---|
| `Build-TouchdownPackage.ps1` | Checks the checklist, raises the version, signs if asked, and makes the platform script and the app package. `-Upload` puts the app in Intune but does not assign it. |
| `Azure\Deploy-TouchdownRelay.ps1` | Builds or updates everything in Azure. `-CheckOnly` only asks Azure whether the plan is valid. |
| `Azure\Export-IntuneCa.ps1` | Saves the public Intune certificates the relay trusts |
| `Azure\Add-TouchdownAlerts.ps1` | Sets up alerts in Teams or by email. It asks questions and sends a test. |
| `Azure\Set-TouchdownMailbox.ps1` | Lets the relay send from one mailbox only. The script above runs it. |
| `Azure\Set-TouchdownWebhook.ps1` | Adds, lists, tests or removes a Slack or Teams address |
| `Dev\Show-Window.ps1` | Shows the window with pretend progress |
| `Dev\Start-DevRelay.ps1` | Runs the real relay code on your own computer with a made-up certificate, and keeps data in a folder |
| `Tests\Run-Tests.ps1` | Checks every script for typing mistakes, then runs the client tests in Windows PowerShell 5.1 and the relay and lab tests in PowerShell 7 |
| `Lab\New-TouchdownLab.ps1` | Makes Hyper-V test machines and gets them ready for Autopilot. Stops if signed in to the wrong tenant. |
| `Lab\Start-TouchdownTest.ps1` | Watches the test machines' screens, answers the installer questions and prints PASS or FAIL. It never types a password, pass or PIN. |
| `Lab\New-TestPass.ps1` | Puts a temporary sign-in pass for a test user on the clipboard |
| `Lab\Test-TouchdownReadiness.ps1` | Says whether a version is ready for production. It checks `touchdown.json`, not the test checklist. |

`Lib` holds the helpers these scripts share. The client runs on Windows PowerShell 5.1. The relay and live page run on PowerShell 7.6 in Azure.

---

## Coming next (not built)

> **Nothing in this section exists in the version described above.** The decisions and details are in [`Docs\Plan`](Plan/), starting with [`00-shared-rules.md`](Plan/00-shared-rules.md).

- Edit the checklist online, without building a new package
- Show the policy as typed wording or as a link
- Accept and Decline buttons, with an optional reason
- A printable, protected record of each policy decision
- More detailed messages with wording you can change
