# Touchdown architecture

This describes Touchdown 1.8.0 **as it works today**, traced from the code. It is tested with made-up data. What only a real run can prove is listed in [TASKS.md](../TASKS.md).

For an IT security review, start with [SECURITY-ARCHITECTURE.md](SECURITY-ARCHITECTURE.md).

To set up Touchdown, start with the [README](../README.md).

**Words used here.** A *setup* is one computer that goes through Touchdown once. Its number is the setup ID. In the code and in Azure it is often called a *run*. The *web app* is the app in Azure that serves the four pages: Live, Metrics, Configurator and Digital signage. Setup and Azure call it the live view. An *alert place* is a Teams channel, a Slack channel or a list of email addresses that gets alerts.

File paths are relative to the project folder. Names in `<angle brackets>` stand for values that differ per deployment.

**Contents**

1. [Overview for everyone](#1-overview-for-everyone)
2. [The parts](#2-the-parts)
3. [One computer from start to finish](#3-one-computer-from-start-to-finish)
4. [On the computer](#4-on-the-computer)
5. [From the computer to Azure](#5-from-the-computer-to-azure)
6. [In Azure](#6-in-azure)
7. [The pages](#7-the-pages)
8. [Who can access what](#8-who-can-access-what)
9. [What happens when a part fails](#9-what-happens-when-a-part-fails)
10. [Troubleshooting](#10-troubleshooting)
11. [The separate Intune scripts](#11-the-separate-intune-scripts)
12. [Setup, build, test and lab tools](#12-setup-build-test-and-lab-tools)

---

## 1. Overview for everyone

When someone gets a new work computer, Windows sets it up over the internet and installs their apps. That can take a while, and it is hard to tell what is finished.

**For the person,** Touchdown shows a small checklist window at the desktop. Each item turns green when it is done. Some items need the person, such as signing in to OneDrive, and have a button. A company policy can be one of the steps. The person checks a box and accepts it, or declines it if you allow that.

**For IT,** a web page shows every setup heard from in the last 7 days and looks for news every 3 seconds. Teams, Slack or email can get an alert when a setup starts, is done with pre-provisioning, resumes after it, finishes, takes too long, does not finish or goes quiet, and when a policy is accepted or declined. A searchable history is kept for a year by default. Each policy answer also gets its own printable record.

There are four parts:

| Part | What it does |
|---|---|
| The window | Shows the checklist to the person and checks each item. |
| The sender | Works in the background on the same computer. Keeps a log and sends news to Azure. |
| The relay | A small service in your Azure. Checks that the computer is yours, then passes the news on. |
| The pages | What IT looks at: Live, Metrics, Configurator and Digital signage. Only people you add can open them. A TV can show Digital signage with a code |

Things worth knowing:

- **It only runs on new computers**, unless that rule is turned off.
- **It keeps working offline.** News is saved on the computer and sent later.
- **There are no passwords or alert links on the computer.** It proves who it is with the certificate Intune gave it.
- **It cleans up after itself.** When the first person is done, only the logs and a small registry note stay in the shared locations. If there is a policy, it stays until the policy is accepted.
- **It is a setup record, not a security control.** Someone determined could fake a green check, or a policy answer, on their own computer.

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
        QN["Alert queue"]
        LA["Log Analytics"]
        KV["Key Vault<br/>alert links"]
        RS["Records storage<br/>checklist, people, alert places,<br/>policy records"]
        SR["SignalR<br/>optional"]
        LV["Web app<br/>Live, Metrics, Configurator,<br/>Digital signage"]
        R --> T
        R --> QH
        R --> QN
        R -->|adds records| RS
        RS -->|checklist| R
        R -.->|news| SR
        QH -->|History function| LA
        QN -->|Notify function| CH
        KV --> R
        T --> LV
        RS <-->|records, settings| LV
        LV -->|saves alert links| KV
    end
    INT["Intune"] -->|installs| PC
    S -->|HTTPS and device certificate| R
    R -->|checklist| S
    R -->|is this computer ours?| INT
    CH["Teams, Slack or email"]
    IT["IT staff"] -->|Microsoft sign-in| LV
    SR -.->|instant updates| IT
```

The History and Notify functions are part of the relay app. They are drawn on the arrows to keep the picture simple.

| Folder | What is in it |
|---|---|
| `Client` | Everything that runs on the computer |
| `Relay` | The relay app. The shared code is in `Relay\Modules\Touchdown.Relay` |
| `LiveView` | The web app. `LiveView\Shared` holds the look and the behavior of all pages, see its [README](../LiveView/Shared/README.md) |
| `Azure` | The Azure template, and the scripts that build, check, change and remove it |
| `Intune` | Separate scripts that go well with Touchdown |
| `Remediation` | An Intune remediation that finds and restarts stuck setups |
| `Lib`, `Dev`, `Tests`, `Lab` | Build helpers, local tools, tests and test machines |
| `Setup.cmd`, `Start-TouchdownSetup.ps1` | The guided setup |
| `touchdown.json` | The full example of a checklist, with a policy. `touchdown.starter.json` is the short one Setup starts with |
| `VERSION` | The version of this release |
| `touchdown.schema.json` | The rules a checklist must follow |

**The functions in the two apps**

| App | Function | What it does |
|---|---|---|
| Relay | `Events` and `EventsApi` | Take reports from computers, at `/events` and `/api/events`. Both run the same code. |
| Relay | `Config` | Hands the online checklist to computers, at `/api/config` |
| Relay | `Warm` | Gets the relay ready while it starts, at `/warm`. Azure asks for it before it sends computers. It answers OK, and nothing else |
| Relay | `History` | Moves events from the history queue to Log Analytics |
| Relay | `Notify` | Sends the alerts in the alert queue. It looks for new ones at least every 2 seconds (`maxPollingInterval` in `host.json`), so an alert leaves right after the report that caused it. Each of the three queues runs at most 3 messages at a time (`batchSize` 2 plus `newBatchThreshold` 1), so a slow Teams cannot hold up the reports |
| Relay | `TestAlert` | Sends the test an admin asks for in the Configurator. It takes only the ID of a place and a time from the queue, and drops anything older than 10 minutes |
| Relay | `Watch` | Every 15 minutes: says in the log which version runs, checks the health of Touchdown itself, queues an alert for each setup that went quiet, and removes old setups |
| Relay | `Report` | Every 15 minutes: checks whether a report is due, and puts it in the alert queue. Writes down which identity the relay has, for the line in the Configurator |
| Web app | `Page` | Live, at `/live` |
| Web app | `Board`, `Home` | `/board`, the address Live had before, and `/` both go to `/live` and keep what comes after the `?`. So links in older alerts keep working |
| Web app | `Settings` | `/settings` goes to `/builder`, because the page is called the Configurator |
| Web app | `Live` | The data for Live, at `/live/data` |
| Web app | `LiveOlder` | The setups last heard from 7 to 30 days ago, at `/live/older`. No logs |
| Web app | `Metrics` | Metrics, at `/metrics` |
| Web app | `MetricsData` | The numbers for Metrics, at `/metrics/data?days=1`, `7` or `30`. No names of people or computers |
| Web app | `Wall` | Digital signage, at `/wall` |
| Web app | `WallData` | The counters, the sentence and the computers for Digital signage, at `/wall-data` |
| Web app | `Tv` | Digital signage on a TV, at `/tv`. Opens without a sign-in, and has no data in it |
| Web app | `TvCode` | Takes the 8-digit code of a TV, at `POST /tv-code`. Opens without a sign-in |
| Web app | `TvData` | What an admin chose for a TV that was added, at `/tv-data`. Opens without a sign-in, and needs the cookie of that TV |
| Web app | `WallTvs` | The page with all displays, at `/wall-tvs`. The Digital signage tab of an admin. Here they make, cancel and revoke codes and access |
| Web app | `WallTvList`, `WallTvAdd`, `WallTvChange`, `WallTvExtend`, `WallTvPeople`, `WallTvRemove` | The TVs and the codes that wait, at `/api/wall-tvs`, and `add`, `change`, `extend`, `people` and `remove` under it. Admins only |
| Web app | `WallLibrary` | Each change of a playlist or a group of displays, at `/api/wall-library`. Admins only |
| Web app | `Negotiate` | A ticket for instant updates, at `/negotiate` |
| Web app | `Record` | One policy record to read or print, at `/record/<number>`. Admins only |
| Web app | `Me` | Who is signed in and their role, at `/api/me` |
| Web app | `Builder` | Configurator, at `/builder`. A viewer is sent to `/live` |
| Web app | `BuilderData` | The checklist online now, the versions before it, the access list and the allowed sites (`linkSites`) from `builtin.json`, at `/api/builder`. Admins only. No `linkSites` in the answer means `builtin.json` is missing or damaged |
| Web app | `BuilderVersion` | One older checklist, at `/api/builder/version?name=<name>` |
| Web app | `BuilderPublish` | Puts a changed checklist online, at `/api/builder/publish` |
| Web app | `BuilderAccess` | Reads and saves who is an admin and who is a viewer, at `/api/builder/access` |
| Web app | `BuilderAlerts` | The alert places and the example alerts, at `GET /api/builder/alerts`. Never a link |
| Web app | `BuilderAlertSave` | Adds or changes one place, at `POST /api/builder/alerts` |
| Web app | `BuilderAlertRemove` | Removes one place, at `/api/builder/alerts/remove` |
| Web app | `BuilderAlertTest` | Asks the relay for a test, at `/api/builder/alerts/test`. One a minute for each place, 10 an hour in all. With `about: report` it asks for the report instead |
| Web app | `BuilderReport` | Makes the report as a file for the admin who asks, at `/api/builder/report`. Nothing is sent or kept |
| Web app | `BuilderApps` | Looks up the Windows apps in Intune, at `POST /api/builder/apps`. Only works when somebody turned it on. See [apps from Intune](#apps-from-intune) |

---

## 3. One computer from start to finish

```mermaid
sequenceDiagram
    autonumber
    participant I as Intune
    participant S as Sender (SYSTEM)
    participant W as Window (person)
    participant R as Relay
    participant T as IT (pages and alerts)

    I->>S: Platform script installs Touchdown during device setup
    S->>R: Is there an online checklist?
    R->>S: The checklist, if there is one
    S->>R: setup: installed and reporting
    R->>T: Live shows "Device setup", and the alert "Autopilot enrollment started" goes out
    loop While apps install
        S->>R: Apps found, Intune and Windows news
    end
    Note over W: The person signs in
    S->>W: Starts the window task
    W->>S: started (through the drop folder)
    S->>R: started
    Note over W: Stays hidden until the desktop is showing
    loop Until every required item is done
        W->>S: What changed
        S->>R: What changed
    end
    W->>S: completed
    S->>R: completed
    W->>S: policy opened, accepted
    S->>R: accepted
    R->>T: Alert "Policy accepted", and a policy record is saved
    W->>S: done (the person finishes or closes the window)
    S->>R: done
    R->>T: Alert "Ready to work"
    S->>S: Everything is sent: remove all but the logs
```

A setup has its own ID and begins when Touchdown is installed. The first person to sign in takes over that same setup, so the total time on the pages includes device setup.

Only time that the computer is on and awake counts. If nobody signs in for 48 of those hours (`giveUpHours`), the sender says so once (`quiet-on-purpose`), stops reporting the waiting computer, and stays ready. The relay then does not say "No contact", if it can believe that line: nobody is known for this setup, and the relay itself heard of it for the first time at least `giveUpHours` before (of the checklist that is online, otherwise 48, with one hour of room) and never less than 24 hours (`Test-TdHushRight`). Otherwise it is a silent computer like any other, also when `giveUpHours` is less than 24. Live says "Stopped reporting on purpose, last heard from" and the time. When it still misses an app it needs, it counts under Needs attention. It reports again as soon as somebody signs in. If somebody did sign in and it still is not finished after 48 of those hours, the setup is marked failed. Their time starts when they sign in, not when the computer was prepared. There is also a final limit: 14 days on the calendar, however little the computer was on. A computer that comes back after that still gets one hour first, so a setup never fails while the computer starts. When the clock was wrong and goes forward by more than a day while the sender runs, the start of the setup moves along (`Move-TdRunClock`).

If the person declines the policy, a `declined` report goes out instead, and the window asks again at the next sign-in. See [the policy step](#46-the-policy-step).

---

## 4. On the computer

### 4.1 How it gets there

Setup makes the platform script. `Build-TouchdownPackage.ps1` makes both files below, and signs them if you ask. Both install the same thing:

| File | How Intune uses it |
|---|---|
| `Output\Touchdown-PlatformScript.ps1` | A platform script. Intune runs these before apps, so Touchdown lands early and can report on device setup. |
| `Output\Touchdown.intunewin` | A normal Windows app (Win32). Intune sees it as installed when `Version` in the registry is high enough. |

The platform script must be set to run as SYSTEM, in 64-bit PowerShell, with the signature check off. The check can be on when you build with `-CertificateThumbprint` and the computers already trust that certificate as a Trusted Publisher before the script arrives. Nothing here puts the platform script in Intune: you add it by hand. Setup shows the steps, and `-Check` looks whether it is there when it is allowed to. `-Upload` of the build is only for the Windows app. What the platform script does (`New-TdPlatformScript` in `Lib\Touchdown.Build.ps1`):

1. The whole package is inside the script as text. The script checks its SHA-256 fingerprint. This catches damage, but not tampering, because the fingerprint sits in the same file. When the script is signed, the signature covers the package too.
2. It unpacks into a new folder under `C:\Windows\Temp` that only SYSTEM and administrators can open.
3. If the scripts inside are signed, it puts each signature back at the end of its script. The files are then exactly the signed ones.
4. It runs `Install-Touchdown.ps1`, then deletes the folder.

**Size.** Intune takes a platform script of less than 200 KB. Unsigned it is about 135 KB. Four things keep a signed one below the limit:

- **The comments come out.** The build takes the comments, empty lines and the spaces that only people need (also in the XAML and the schema, and the explanations in the schema) out of Touchdown's own scripts before it signs them (`Compress-TdClient` and `Remove-TdComment` in `Lib\Touchdown.Build.ps1`). It stops when that would change the code. Your own scripts in `Checks`, and scripts that are signed already, stay as they are. The scripts with comments are in the `Client` folder.
- **The signatures travel together.** Each one is 13 to 17 KB of text and nearly the same as the others, but as text a zip cannot see that. So the build keeps them in one file, `signatures.bin`, inside the package.
- **Two scripts travel as one.** Each signed script costs about 4 KB, because a part of every signature is different. So the build puts `Touchdown.SetupLog.ps1` behind `Touchdown.Sender.ps1` and takes the line that loads it out of `Send-Touchdown.ps1` (`Join-TdClient`). In the project they stay two files. A note of one line keeps the old name in the package, and it has to stay: an installer from before this looks for that file, and without it would take a newer Touchdown for a broken one and put its older version back. Nothing runs the note, so it is the only script without a signature. An update removes the older, separate file like all other program files. In a package that you put together from signed scripts, they stay two files.
- **The files are made smaller as one piece.** They go into the zip as they are, and the whole zip is compressed after that. The scripts look alike, so this saves about 6% more than each file by itself.

The build says how much room is left. If the script is still too big, it warns you, and still makes the app package. Large logos are the usual reason.

### 4.2 What the installer does

`Client\Install-Touchdown.ps1`, in order:

1. Switches to 64-bit PowerShell if needed.
2. Closes off logs that an older version left readable.
3. If the first person already finished, it only updates the version number and stops. That is also so while the sender only still looks at what was open at the finish, see [After the finish](#after-the-finish). It repairs the files when the sender or the progress of a setup is gone. The version number never goes down.
4. Checks that the computer is new. New means nobody has signed in yet, or the first person did so less than 24 hours ago. The accounts Windows uses during setup and the built-in Administrator do not count. A computer that is not new gets `Status = skipped` and `Version`, and nothing else.
5. If the same version is already there and whole, or a newer one is, it leaves it alone.
6. If the new scripts are signed and this computer does not trust the publisher (`LocalMachine\TrustedPublisher`), it stops here with code 1. The Touchdown that was there keeps running.
7. Stops the old tasks and programs.
8. Protects against a planted folder. A link is removed. A folder with an untrusted owner is renamed to `Touchdown.untrusted-<time>`.
9. Creates each folder together with its permissions, so nobody can get in between, and copies the files. An update keeps progress, logs and unsent reports. A folder or file inside `Private` or `Logs` that someone else made is moved to `Touchdown.untrusted-<time>`.
10. Adds the event log source and the two scheduled tasks, and starts both.
11. Clears the list of app problems, and writes `Version` last, because that is what tells Intune the install worked.

An install and an uninstall do not run at the same time. The second one waits, 2 minutes at most. The sender is also started every 15 minutes, counted from a day ago, so a clock that is set back does not stop that.

Other modes: `-Uninstall` removes everything including logs, but only from a folder that Touchdown made, and it never goes through a link. `-Cleanup` is what the sender runs at the end, and `-AnyDevice` skips the new-computer rule for testing.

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
- It is one page, in this order: what the person does, the apps that install by themselves, then the policy. A part with nothing in it is not shown.
- The size follows the checklist and the screen (`Get-TdLayout`). More than 6 apps get two columns and more than 16 get three, if the screen is wide enough. A short screen gets two columns from 4 apps. It scrolls only when it does not fit, and the bar with the buttons at the bottom always stays in view.
- Checks run every `checkSeconds` (5 by default) on their own thread, so the window does not freeze. Each check gets 3 minutes. After that the other checks go on without it, and it is asked last. After 3 times it is not asked again, and the row says "Windows did not answer." The time limits keep counting.
- An item can check for a running program, a service, a Store app, an installed app, an MSI, a file, a registry value, OneDrive (see below), or the result of a script.
- An item past its `timeoutMinutes` turns red, but can still go green. If the sender found out from Intune's logs why an app failed, the red row says so. If everything left is red, the window says that some apps did not finish, and offers a button to open a ticket when `ticketUrl` is filled in.
- `timeoutMinutes`, `overdueMinutes`, `slowAfterMinutes` and the time shown in the window count only while the computer is on and awake (`Add-TdUsedTime`). Nights, weekends and sleep do not make a row late. A restart loses a minute at most. "Setup started" is still the real clock time.
- A yes or no to the policy is kept in `state.json` until its note for the sender is really on the disk (`Send-Answer`). If that fails, it is tried again every 5 seconds while the window is open, and then at the next sign-in. The sender counts the same answer once.
- If someone signs out or shuts down while the finished window is still open, the next sign-in reports that setup is complete and that the window was closed (`Send-Leftover`). The window does not open for that.
- Closing early is fine, unless the policy must be answered. It comes back at the next sign-in.
- **It comes back in front when something covers it by itself** (`Update-TdFront`, twice a second). When another program opens over a fifth of the window or more, and the person has not pressed one of Touchdown's buttons in the last minute or used anything else in the last 30 seconds, Touchdown goes back in front without taking the keyboard focus. Everything else counts as the person's own choice and stays in front.
  - Clicking or typing in a window makes it theirs. Touchdown then stays behind it for as long as that window exists.
  - It goes in front of the same window 3 times at most, so two windows never keep fighting.
  - It never goes in front of a program from the Windows folder (sign-in, Hello, permission and Explorer windows are there), or one it may not look at, such as a program running as administrator. It stays below windows that are set to be always on top.
  - It does nothing while it is minimized, or while the computer is locked.
  - A click or a key is noticed because Windows reports input while the mouse stands still. Touchdown sees only that there was input, never which key. It does not use a keyboard hook, and none of this is saved or sent.

**The OneDrive check** (`Test-TdOneDrive`) turns green only when all of this is true. The row and the log say which part is missing.

1. **Signed in.** OneDrive is running, and its work account (`Business1` in the registry) has an email address and a sync folder that exists.
2. **Backed up,** only with `"backup": true` on the check. Windows says Desktop, Documents and Pictures are inside that folder. Without the setting this part is skipped.
3. **Syncing.** Windows is asked with [CfGetSyncRootInfoByPath](https://learn.microsoft.com/en-us/windows/win32/api/cfapi/nf-cfapi-cfgetsyncrootinfobypath) what OneDrive last reported. Lost connection, stopped or an error is not good. Then the backed-up folders are looked at: as long as one is not marked as a cloud folder, the step stays open and the log says which folder. After that, idle or busy is good. If there is no report, or it says not connected, the step is green only when Windows marks every one of those folders (or the OneDrive folder itself) as [in sync with the cloud](https://learn.microsoft.com/en-us/windows/win32/api/cfapi/ne-cfapi-cf_placeholder_state).

Good to know:

- **It never guesses.** If Windows gives no answer, the step stays open. After its `timeoutMinutes` (60 in the sample) it turns red. Once everything left is red the person can close the window, also when the policy must be answered. It can still go green later.
- Once green it stays green through a break in syncing, unless the item has `"latch": false`. It does not stay green when the person signs out, OneDrive is closed, or a folder is not backed up anymore. Then setup does not finish until OneDrive is proven to work again.
- The Windows calls are documented. That OneDrive reports its status through them, and the `Business1` registry values, are not documented by Microsoft.
- It relies on Files On-Demand, which is on by default. With that switched off, Windows may have nothing to report.
- A Touchdown from before the `backup` setting refuses an online checklist that has it. Update the computers first.

"Copy details" puts the details on the left of the window (model, memory, network name and so on) on the clipboard. The button says whether it copied, and so does the log. The window does not send the details. The sender reports some of the same facts itself, such as the model and the Windows version.

**Your own look and words.** All of these are optional parts of the checklist. A checklist without them looks the way it always did.

| Setting | What it does |
|---|---|
| `brand.logo` | A PNG picture, written as text, in place of the company name. Shown at most 180 by 32. Save it at most 360 by 64, so it is sharp on every screen. |
| `brand.logoDark` | The logo on a dark window. Left out: `logo` is used there too. High contrast uses it when its background is dark. |
| `brand.icon` | The taskbar icon, 64 by 64. |
| `brand.theme` | `auto` follows Windows, and is what you get when you leave it out. `light` and `dark` stay that way. Windows high contrast always wins. |
| `brand.glass` | Left out or `true`: on Windows 11 22H2 and newer the wallpaper shows through softly. `false`: always plain. It is also plain with high contrast, transparency effects switched off, battery saver, a remote session or no graphics hardware, and when Windows answers with an error. Windows itself makes it plain while another window has the keyboard focus. |
| `words` | Your own headings, row words, button texts and decline question, at most 200 characters each. The names are in `touchdown.schema.json`. Left out: our wording. `{n}` in `reasonAsk` becomes the smallest number of characters. |

- A picture in the checklist wins over `logo.png` and `icon.png` in the Client folder.
- Each picture is at most 40,000 characters of text. One that is broken, not a PNG, or over 1000 pixels on a side is left out, and the window opens without it.
- The logo and colors change along when Windows changes its look while the window is open.
- With `signOutOnDecline` on, the warning about being signed out and losing unsaved work always comes before your `declineText`. It cannot be changed.
- Screen readers hear your words too. The log always keeps our wording, so it can be searched.
- A Touchdown from before one of these settings refuses an online checklist that has it, and keeps its last good one. Update the computers first. The scripts and the Configurator leave `brand.glass` out online unless it is `false`.

### 4.5 The online checklist

You can change the checklist in Azure without a new package, in the Configurator (`/builder`) or with `Azure\Set-TouchdownChecklist.ps1`. The copy in the package is the built-in one. The code is in `Client\Touchdown.Config.ps1`. The Configurator uses that same file, so it refuses exactly what a computer would refuse.

1. The sender asks the relay for it every 15 minutes, and sooner after a failure. It never holds up the window.
2. It checks the whole checklist before using it: at most 256 KB, and the same rules as the built-in one. One bad line and all of it is refused.
3. A good copy is saved as `touchdown.online.json`. A window that is already open keeps the checklist it started with.
4. If the relay cannot be reached, or has no checklist, the computer carries on with what it has.

**What an online checklist cannot do:**

- Change the relay address or the version.
- Open a program, open an item by itself, start a task or run a script that the built-in checklist does not have. New buttons can only open `https` links.
- Check a file that is not on the computer's own drives.
- Turn on `mustAnswer` or `signOutOnDecline` when it is off in the built-in one. `touchdown.json` has both on. The starter checklist has no policy, so there both count as off.
- Link to other sites than the ones in `linkSites`, when the built-in checklist has that list. The links are the policy, the help desk and the buttons. A site includes everything below it. No list means any `https` site. Computers only use the list built into their package. It is never put online, and the Configurator refuses links outside it. Setup asks for the list when there is none yet, suggests your own domain and the sites your links use now, and copies it from the last script into each new one.

### 4.6 The policy step

The `accept` part of the checklist sets it up. The step can be answered once setup is done.

| Setting | What it does |
|---|---|
| `mode: text` | Shows typed wording. The box turns on when the person has scrolled to the end. |
| `mode: link` | Shows a link. The box turns on after the link was opened. |
| `allowDecline` | Adds a Decline button. It asks "Are you sure?" with room for a reason, up to 500 characters. |
| `declineReasonMin` | How many characters that reason needs, from 1 to 200. The decline button stays off until then. Extra spaces do not count. 0 or left out: a reason is optional. Only the window checks this. |
| `mustAnswer` | The window cannot be closed until the person answers, except when setup is stuck. If the window goes missing, the sender starts it again within about a minute. |
| `signOutOnDecline` | Declining signs the person out by force. **Unsaved work is lost.** The window warns first, and hands the answer over before it signs out. |

The last two are on in `touchdown.json`. An online checklist can turn one on only when it is on in the built-in one.

Accepting counts when the person checks the box and clicks Accept. After a decline, the window asks again at the next sign-in. Nobody who accepted is asked again when the policy changes.

### 4.7 The sender

`Client\Send-Touchdown.ps1` works in a loop. It hears about a new Windows event at once, checks twice a second whether one of Intune's logs got longer or the window left a note, and starts the next round when there is something to do, or after 3 seconds at most:

1. Starts the window if someone just signed in, plus any tasks named in `startTasks`.
2. Reads new notes from the drop folder. Notes that could not be handled are tried again about every 3 seconds.
3. Looks at Windows and Intune for news (`Touchdown.SetupLog.ps1`), in two ways:
   - **A quick look**, as soon as one of Intune's log files gets longer or an event we care about is written. It reads only what is new. Its lines go out before the full look starts.
   - **A full look** at everything: also the registry, running and installed programs, and health. It pauses at least 15 times as long as the look took: 5 to 20 seconds, and 30 seconds once all apps are there and the computer waits for its person. So looking takes a small part of one processor. A computer that waits for its person, with everything sent, also comes by every 9 seconds instead of 3. Windows' events, Intune's logs, the desktop and notes are asked about as often as before, so no line is later.
   - **Nothing is done twice.** Each event is read and put into words once, and the same event again only counts (`Read-TdNewEvent`, `Get-TdKnownFact`). Intune's log files are only opened when they changed. The names to take out are looked up once a minute.
4. Gives up on setups that are too old: `giveUpHours` with the computer on, or 14 days (`Stop-TdOldRun`). A computer that nobody has signed in to is never given up on. At that limit, and after an hour without news, it only goes quiet: one last line with the ID `quiet-on-purpose`, then no health lines and no "still here". A note from the window cannot use that ID. It keeps its setup and what it knows about pre-provisioning, also after weeks switched off, and goes on with the next news or the first person.
5. Sends what is waiting, at most one round of reports every 2 seconds (`$breathe`), with half a second between the reports of one round, so a busy setup does not flood the relay. What Windows writes about its setup screens does not wait for that pause. After a failed report it waits, but [not longer than needed when the network comes back](#52-from-the-sender-to-the-relay). While a setup is active, or finished but the policy is not answered, it also says "still here" every 2 minutes.
6. When the first person is done, writes the result to the registry. When something was still open, it [keeps looking for a while](#after-the-finish). Then it cleans up.

With nothing to do for 10 minutes it stops. The task starts it again.

**When a part fails or hangs.** Each part of a round works on its own. If one fails, the rest goes on, and IT gets one line: "Touchdown had a problem with ...". A question to Windows (CIM) gets 30 seconds. If a part gives no answer for 10 minutes while the computer is awake, the sender writes `sender-error.txt` and ends itself (`Start-TdWatch`). The task starts it again within 15 minutes, and IT gets a line that starts with "Touchdown stopped by surprise". The part that hung is then left out for the first hour, except reading notes and sending reports. When the full look hung, only that one is left out: the event logs and Intune's log files are still read, so a red screen is reported at once. When reading those hung, it is left out for 10 minutes.

These lines are about Touchdown itself. On Live they are yellow and have the source Touchdown. In a downloaded log their component is Computer. They never count as a failed app or a failed setup.

**Other lines that Live treats in its own way:**

| Line | Component in a downloaded log | Color |
|---|---|---|
| The setup screen started again after the red screen. | Autopilot | None |
| Other lines of Autopilot, the setup screen, the red and green screen, and Reseal | Autopilot | As the line says |
| Starts, standby, updates, and errors from other Windows logs | Windows | As the line says |
| All apps on the checklist are installed. Nobody has signed in yet. | App | Green |
| The computer went into standby, or woke up | Windows | None |
| ... no longer had its oldest events when it was read ... | Touchdown | Yellow |
| ... can be read again ... | Touchdown | None |
| Any line with "This can also come in a setup that goes well." | As usual | None, also when Windows calls it an error |

**How fast.** Measured with made-up lines and a pretend relay that needs about 1.2 seconds to answer, on a computer made twice as slow: a line typically reaches the relay after 2.4 seconds, and 1 in 10 takes longer than 4.7. Not measured yet on a real setup. Live adds its own wait of up to 3 seconds, or less with instant updates.

**Windows events come in live** (`Start-TdEventWatch`). Windows tells the sender about each event with a number we use, the moment it is written. That message arrives on another thread and waits in a queue of PowerShell. The sender looks in that queue ten times a second, and only then reads the log in the normal way, from the number of the last event it read. So a message that gets lost does no harm: the sender also asks each log about once a second, and searches all of them every 5 minutes and after a restart. A full look stops early when the setup screens wrote something.

Measured with the real loop, a real Windows log and a pretend relay on the same computer: 0.1 to 0.3 seconds from the event to the relay. It can take longer when the sender is in the middle of something: a slow part of a full look (about 1 second), or the online checklist (15 seconds at most). While the relay answers late, a line is saved and goes out with the next report. Without a network the line waits on the disk and keeps its own time. Not measured on a computer in Windows setup yet.

**From the relay to Live.** With [instant updates](Instant-Updates.md) the line goes to every open page at the end of the same report. Without them the page finds it when it asks again: 3 seconds, and up to 2.5 more because the answer is shared for that long. With many setups it is shared longer, up to 30 seconds. See [Live](#live).

**Kept cheap.** An event log is searched only when it has a new event with a number we use (`$script:EventIds`), and every 5 minutes to be safe. What was already said (`said.json`) stays in memory and is saved before new lines are queued, otherwise about every 30 seconds. The lines of one look are queued together (`Add-TdLine`), which is about 5 times less work than one by one.

**When the computer stops halfway.** Each look saves in this order: `said.json` with the new lines in it, then the setup with their numbers, then the lines themselves. So after a power cut or with a full disk, the next look knows what is still to do. It queues the same lines under the same numbers. Nothing is lost and nothing comes twice. The relay only takes a higher number than the last one, so nothing else of that setup goes out before those lines are queued (`Restore-TdPending`). When that does not work for 5 minutes, the rest goes out first and the lines get new numbers. When `said.json` is only locked, the look is tried again later. Only a damaged one is started over. Waiting goes by a stopwatch, so a clock that is set back during setup does not stop it.

**What the detailed log reads:** Intune's own log files, the setup screen status and app states in the registry, Windows event logs, installed programs, and the computer's health until setup is finished: every 30 seconds for about the first 2 hours, then every 5 minutes, later every 30 minutes, and 500 lines at most. The processor number is the average since the last health line, and only the first one is a snapshot. From an install command it sends only the program or package file name and the names of switches and properties. Every value becomes `***`. **Left out on purpose:** what scripts print, values in command lines, location, internet address, Wi-Fi and VPN names, and names of local accounts.

**Every warning, error and critical event** of these logs becomes a line, whatever its number (`Get-TdTroubleFact`, `$script:ErrorLogs`):

| Log | If it cannot be read |
|---|---|
| `Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot` | one line says so |
| the same provider: `/ManagementService` and `/Diagnostics` | nothing: not every Windows has them |
| `Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin` | one line says so |
| the same provider: `/Operational`, `/Enrollment`, `/Sync` and `/Autopilot`, where newer versions of Windows write about enrolling, syncing and the setup screen | nothing |
| `Microsoft-Windows-AAD/Operational` | one line says so |
| `Microsoft-Windows-User Device Registration/Admin` | one line says so |

- They come in live, like the events of the setup screens. They keep the normal pause of 2 seconds between two reports. `said.json` holds the number of the last event of each log, so what was written while the computer was off, or before Touchdown started, is read at the next start. Each line has Windows' own time, however late it is found.
- A line starts with plain words or Windows' own, then the level, server error code, HRESULT, HTTP status, and the MS-CV or correlation ID. Those come first, because a long line loses its end: "Autopilot: Windows did not get a device link address (error, PreassociationNotFound, status 404, MS-CV ...). This can also come in a setup that goes well. No preassociations found."
- The same event with the same code and the same words is said once. Numbers, IDs and times in the words do not count, so three policies that fail give three lines, and one policy that fails three times gives one. It is said again only when it was seen 10 times, 100 times and so on, and not in the first 5 minutes: "Seen 12 times since 21:57 (computer time): ...".
- Events 404 and 454 (a setting that Windows refused) say which setting, the code and Windows' reason: "A setting was not accepted by Windows: ./Device/Vendor/MSFT/... (HRESULT 0x80070032, The request is not supported)." Event 454 often comes a dozen times in a second. Settings with the same code then share one line: "12 settings were not accepted by Windows, in Policy (HRESULT ...). First: ...". It waits until no more came for 5 seconds, so it can be up to 30 seconds late. Details has the first event in full, and the record number and path of the others. Each setting is still counted by itself. "Autopilot policy [...] not found" (event 100) works the same way.
- **Events that differ only in one quoted name** work the same way, in every one of these logs: "Device management reported an error (HRESULT ...) 12 times, each with another name. First: ...", and then Windows' words. One alone reads as always. An event with a number for support (MS-CV or correlation ID) stays a line of its own, because that number would get lost. After a red screen Windows makes its own diagnosis, and that writes about 75 warnings in a second (event 1508 in `/Diagnostics`). That line says: "Autopilot's own diagnosis in Windows did not know 75 events that it looked at (warning). This is only about that diagnosis, not about a step of the setup."
- **LAPS** (the password of the local administrator): Windows refuses these settings until the computer is joined, and says so in its own log (`Microsoft-Windows-LAPS/Operational`, event 20000). That is one line: "The local administrator password settings (LAPS) wait until the computer is joined to Microsoft Entra ID." The computer joining Microsoft Entra ID (event 10068) or Active Directory (10070) at or after the error means that it was waiting, also when we read all of it later. Only the first such event counts. An error after that is a real one. After sign-in a line says whether the settings are in place, and "not in place yet" only when we saw them coming. Events 10029 and 10018 say that the password was saved in Microsoft Entra ID or Active Directory, 10028 and 10017 that it was not, and 10013 that the account is missing. Four more say what went wrong: Windows could not carry out the settings (10005), could not set the new password (10019), could not find Microsoft Entra ID (10025) or could not sign in to it (10026). The password and the account name are never sent. A few good events are read too: 170, 306, 72 and 75.
- Some of these are written in good setups too. Windows even logs some things that went well as a warning. Touchdown gives the level Windows gave. The ones that came in a real pre-provisioning that ended green are in `$script:NormalTrouble`. Their lines say "This can also come in a setup that goes well." The log, the event number, every code and the deciding words all have to fit; the number alone is never enough. For a setting that Windows refused (event 454), only the areas `NodeCache`, `EnrollmentStatusTracking` and `DMClient` count as a whole. In Policy and Defender for Endpoint only these addresses do, and nothing under them: `Policy/Config/System/AllowOOBEUpdates`, `Policy/ConfigOperations/ADMXInstall` and `WindowsAdvancedThreatProtection/Configuration/AadDeviceId`. Two kinds count only for a while: a missing sign-in token until somebody signed in, and "OS Drive not protected" until BitLocker is on. Local users and groups, and the rotation of the recovery password, are never on that list.
- These lines do not count as progress, and neither do the facts about the computer. So a setup that only repeats an error still counts as stuck.
- "One line says so" means: after the second time in a row that the log cannot be read. Another line says when it can be read again.
- When the oldest events of a log are gone before Touchdown read them, one line says that something can be missing.

**Looking back.** Only the first look asks how old an event is, and after that only its number counts, because the clock can be hours wrong during setup.

- *What the setup screens wrote:* all of it, however old.
- *Warnings and errors:* from one day before Windows was installed, or one day before the 4 hours before Touchdown arrived (`$script:LookBack`) when that is earlier. From the first such event on everything counts, in the order Windows wrote it. When all events are older than that, the clock was wrong and all of them count.
- *Updates, restarts and sleep:* 4 hours before Touchdown arrived.
- *Intune's logs:* from their first line. The files Intune put aside in those 4 hours come after Windows' own logs, one in each look and the last two of each log, because one can hold 20,000 messages.

**A time that is not sure.** When a time lies in the future, or is too old to be true in one of Intune's logs, the line gets another one and its source ends with "time estimated". The time in the log is then in `raw`, as `utc`. Live takes those words off the source and shows "estimated" under the time. A downloaded log has "(time estimated)" in that line.

**Facts about the computer** (`Get-TdMachineFact`). Asked once a minute, and said only when they changed: last start, memory and disk kind, maker of the security chip, 2023 Secure Boot certificates, whether the time zone is automatic, network adapters with link speed, DNS servers, proxy of the system account, AC or battery, Windows Hello for Business policy and whose it is, and whether Windows Update or Windows itself waits for a restart.

- *Setup screen settings* come from `HKLM\SOFTWARE\Microsoft\Enrollments\<id>\FirstSync`: which parts are shown, the time limit (`SyncFailureTimeout`) and the buttons (`BlockInStatusPage`). Checked on a real computer: the limit was the one set in Intune. A part that is skipped can have the value 1 or -1.
- *Autopilot profile settings*: only what Microsoft documents is put in words. How the computer joins is in `AutopilotDDSZTDFile.json`, not in the registry. The number `CloudAssignedOobeConfig` is added as it is. Microsoft does not document which part of it means self-deploying, so Touchdown does not say that.
- When Windows' setup account (`defaultuser0`) has a desktop, a line says that it is not a person's.

**The original next to the line** (`raw`). A line from an event log carries `log`, `provider`, `id`, `level`, `record`, `utc` (Windows' own time) and `text` (1000 characters at most). A line from one of Intune's log files carries only `log` and `text`. Download progress, health, registry lines, counts and everything from the window have none. A report stays under 50,000 characters (`$script:MaxReport`). When it would be more, it goes out in parts.

**What Windows itself says about pre-provisioning** (`Get-TdShellFact`). The setup screens write what they do in the log `Microsoft-Windows-Shell-Core/Operational`, events 62406 and 62407. Each has a name, and that is what counts. The names are in one small table, `$script:ShellNames`. Every line gets Windows' own time, also when it is found later. No event is left out for its age.

| Mark (`itemId`) | Line |
|---|---|
| `win:pre:started` | Pre-provisioning started. |
| `win:pre:again` | The setup screen started again after the red screen. |
| `win:pre:done` | Windows says pre-provisioning succeeded (green screen). |
| `win:pre:took` | Windows measured 9 min 32 s for pre-provisioning. |
| `win:pre:failed` | Windows says pre-provisioning FAILED (red screen): device setup failed at the apps, 1 of 4 installed, after 7 min 56 s. |
| `win:pre:resealed` | Reseal was pressed. |
| `win:pre:unread` | The log where Windows writes about pre-provisioning could NOT be read. |
| none | Setup screen, device setup: started. The same for "finished" and "FAILED", and for "preparing the computer" and "account setup" |

- **A red screen is one line for each try.** Windows needs about 8 seconds and several events for it: first the step that failed (`..._SubcategoryProcessing_Failed`), how many items were installed (event 62406) and the part (`..._Category_Failed`), then `..._ESPProgress_WhiteGlove_Failed`, `Autopilot white glove error` and the result `Failure` with the time it took. Touchdown puts them together. The line goes out as soon as the result is there, or 6 seconds after `..._WhiteGlove_Failed` (10 seconds after `..._Category_Failed`) when the rest does not come. It has the time of `..._WhiteGlove_Failed`. It says "error" only when Windows gives a code for this try, right behind the step: "preparing the computer failed at enrolling in Intune (error 0x80070020), after 1 min 27 s." That code is the `errorCode` of `CommercialOOBE_ESPDevicePreparation_DeviceEnrollment_Failed` in the same log. Event 301 in the Autopilot log has the same code, but that is another log, read apart from this one, and nothing in it says to which try it belongs. Event 301 keeps its own line. A code is forgotten when that part finishes after all, when a new try starts and when the red line is made. A code of a later part is not used. The line never says that the time ran out, because Windows does not write that down.
- **These names are confirmed on a real computer** for two cases: device setup ran out of time at the apps, and enrolling in Intune stopped with an error (`..._DeviceEnrollment_Failed`). Other failures are not seen yet. Their names (`..._TechnicianFlow_FailedDueTo...`, and the other codes for enrolling and for the steps) come from the setup pages that are part of Windows 11. The names for account setup are not seen yet either. Only whole names in the list count, because several other names that end in `_Failed` are written in every good run too.
- **Retry on the red screen is a new try.** It gives a new "Pre-provisioning started" when Windows writes that, its parts are said again, and it ends with its own line. When only a part starts again, the line is "The setup screen started again after the red screen.", because that can also be a normal setup. What the registry still holds of the last try is left out.
- Windows also writes "Applying the ESP Timeout value: 60 minutes". Touchdown does not use it: it is a default from before enrolling, and said 60 when the real limit was 5.
- **The lines of one look stay in the order of their time.** The red alert names only problems with a lower number than the red line, so an app that failed just before it has to stay in front of it.
- Windows says the good end three times. That is one line. What was read and how far it is stays in `said.json`, so a restart repeats nothing.
- The end of a part of the setup screen is also in the registry. That is only the backup: it waits 10 seconds for the event.
- Reseal switches the computer off within seconds. When the line cannot go out in time, it goes out after the next start, with the time Reseal was pressed.

#### After the finish

When the window closes and something is still open or wrong, the sender keeps looking (`Update-TdFollowUp`), so that "Finished with problems" can still become "Ready to work". It looks at:

- the items on the checklist that were not done, also the optional ones,
- apps that Intune could not install or is still installing, and scripts that failed,
- BitLocker, until its protection is on.

When everything was right, nothing of this happens and it cleans up at once. It also does not happen after "Setup failed".

| After the finish | It looks |
|---|---|
| The first 15 minutes | Every minute |
| Up to 2 hours | Every 5 minutes |
| Up to 24 hours | Every 30 minutes, and right after each start of the computer |

Only the time that the computer is on counts. What is open is kept with the setup, so a restart or a sign-out changes nothing. It sends only what changed, in the same words as during setup. Nobody sees anything: the task of the window is switched off, and there is no "still here", no health line and no new online checklist. With nothing to do, it used less than 1.5 seconds of processor time in 20 seconds in the test.

Settings that Windows refused and that still waited for more of their kind are sent at the first look. A new version of Touchdown that arrives in this time only notes its version number. When IT starts the setup over, the task of the window is switched on again.

It ends with one line, and then it cleans up:

- "Everything that was still open is right now: Zoom and BitLocker."
- "Still open 24 hours after the finish: Zoom. Touchdown stops checking."
- "Not checked, because only the person's own window can see it: OneDrive." This can also stand behind one of the other two. It is said for OneDrive, a program that has to be loaded, a check script, and a file in the person's own folders. Such an item stays open.

TPM and Secure Boot are not followed, because nobody turns them on from Windows. When one is off, the last line says so. An item never goes back from done to open.

While the policy still has to be answered, the window and its task stay. The detailed log stops when the window closes, and from then on only these looks go on.

**What the detailed log leaves out or says differently.** These four keep it from sounding worse than it is:

- Windows reports a driver as failed while another install is running (code 0x80240016), again every few seconds. That becomes one line for each update: "Windows update waits for another install to finish". Every other code stays "Windows update FAILED".
- Once device setup is done and nobody has signed in, the line after 15 quiet minutes is "Device setup is done. Nobody has signed in yet.", not "Nothing has moved". Neither counts as activity. When only Touchdown's checklist says so, and not Windows, it is "All apps on the checklist are installed. Nobody has signed in yet." The line "All 9 of 9 apps are installed. Device setup is done." names the checklist as its source.
- While Windows shows its red screen, nothing says that setup is done. Then it is "All 4 of 4 apps are installed. Windows still shows its red screen.", and Intune's line is "Intune says it left the setup screens. Windows still shows its red screen." The relay does not count these two as a finished stage. After any red screen, "Device setup is done." comes only when Windows says that device setup finished or shows the green screen, also when the last app arrives in a later try. And while the screen is red, the computer never counts as waiting for its person.
- Until somebody signs in, Intune's own lines about "the person" are left out. So is its line about installing apps for the computer once they are all there, which it writes again after Reseal. One is not left out: when the Intune Management Extension cannot get a sign-in token, the line gives the error code and says that nobody has signed in yet.
- Newer laptops sleep another way (Modern Standby, events 506 and 507). Only 3 minutes or more count: "The computer went into standby." and "The computer woke up from standby after about 45 minutes."
- The line about a restart or a shutdown says who asked for it. Windows setup asks for it itself, after Reseal for one.
- Intune first walks through all apps without installing them ("SimulatedExecution" in its log). Those lines are ignored.
- A finished computer that waits for its person sends one health line every 5 minutes, not every 30 seconds, so there is room left in the log for the sign-in.
- After a normal shutdown, the restart line also says how long the computer was off, from 3 minutes up. After a power cut it does not, because nobody knows.
- Apps from the Store have almost no download of their own, so they get no line about it.

**App problems.** When Intune's logs say why an app failed, the sender saves the reason in `HKLM\SOFTWARE\Touchdown\Problems`, one value per app. It removes the value when the app is fixed.

**Script results.** Intune's log gives an exit code without saying which script it belongs to. The sender gives it to the script that started last, but never to one whose result is already in the registry. Health scripts write the same kind of line. On Live, a health script that found something is yellow ("Found a problem"), never red: nothing failed to install. It does not count in the number of scripts.

**When it cleans up,** with `runFor` set to `firstUser`:

| How it ended | What happens |
|---|---|
| Finished, and the policy accepted if there is one | Cleans up once the window was closed on the finish screen and everything is sent |
| Finished, but the policy is declined or not answered | Stays installed and keeps asking. **There is no time limit.** |
| Finished, no policy, but the window was never closed | The next sign-in reports it as closed. If nobody signs in again: cleans up after 7 days, see below |
| Failed | Cleans up once everything is sent. It waits up to 7 days for a window that is still open, see below. |
| The relay cannot be reached | Cleans up 7 days after the result, see below, but never while a policy answer is unsent |

"7 days" here is two limits, and both have to be over: 7 days on the calendar, and `giveUpHours` (48) with the computer on since the result. So a computer that was switched off for a week does not clean up as soon as it starts.

**Which result ends up in the registry.** A finished setup wins (`Get-TdMainRun`). If a second person signs in later and never finishes, their own setup is marked failed, but `Status` stays `completed` and the result page stays.

With `everyUser` it stays installed.

### 4.8 Every file and registry location

"Users" means everyone who can sign in to the computer. SYSTEM and administrators have full access to everything in this table.

**Touchdown itself**

| Location | What it is | Users can | After cleanup |
|---|---|---|---|
| `C:\ProgramData\Touchdown` | Program files, `touchdown.json`, `touchdown.schema.json`, and optional `logo.png`, `icon.png` and `Checks` | Read | Removed |
| `C:\ProgramData\Touchdown\touchdown.online.json` | The last good online checklist, without the relay address and message wording | Read | Removed |
| `C:\ProgramData\Touchdown\Drop` | Notes from the window | Add files, not list them | Removed |
| `C:\ProgramData\Touchdown\Private\Queue\<run>` | Reports not sent yet, one file each. `Held` inside it has reports about how the setup is doing that the relay refused. | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\Queue\<run>.info` | What is needed to send those reports if the setup itself is gone | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\Runs\<run>.json` | Progress of each setup | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\Runs\<run>.json.bak` | Second copy of the progress, used when the first is damaged | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\Runs\<run>.json.damaged` | Mark that both copies were damaged. Goes away when the setup is put together again from the audit log | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\online.json` | What the sender remembers about the online checklist | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\setup-reported` | Remembers that this computer was already reported | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\policies.json` | The last 20 policies this computer's checklists had, to check what an answer says it was about | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\late.json` | The last number of a setup whose own file can be gone, and the late policy answers it already got. Has a copy, `late.json.bak` | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\said.json` | What the detailed log has said, so it does not repeat itself | Nothing | Removed |
| `C:\ProgramData\Touchdown\Logs\Touchdown.log` | Log for people. Opens in CMTrace. Older part: `Touchdown.lo_` | Nothing | Kept |
| `C:\ProgramData\Touchdown\Logs\touchdown-audit.jsonl` | Audit log, one line per action. A damaged report is made again from it. Older part: `touchdown-audit.old.jsonl` | Nothing | Kept |
| `C:\ProgramData\Touchdown\Logs\Touchdown-Certificate-<serial>.html` | A page showing the result | Nothing | Kept |
| `C:\ProgramData\Touchdown\Logs\sender-error.txt` | Why the sender stopped, if it did not mean to. The next start tells IT once, and renames it to `sender-error.old.txt` | Nothing | Kept |
| `C:\ProgramData\Touchdown.untrusted-<time>` | A folder that was there before Touchdown and was not trusted | Unchanged | Kept |
| `%LOCALAPPDATA%\Touchdown\state.json` | This person's progress | Change their own | Kept |
| `%LOCALAPPDATA%\Touchdown\state.json.bak` | Second copy of it | Change their own | Kept |
| `%LOCALAPPDATA%\Touchdown\error.txt` | The last crash of the window, if any | Change their own | Kept |
| `C:\Windows\Temp\Touchdown-<id>` | Unpacked files while the platform script runs | Nothing | Removed right after install |
| `HKLM\SOFTWARE\Touchdown` | `Version`, `Status`, `NewDevice`, `InstalledBy`, `InstalledUtc`, `FinishedUtc`, `User`, `ResetToken` | Read | Kept |
| `HKLM\SOFTWARE\Touchdown\Problems` | Why an app failed, one value per app | Read | Removed |
| Event Viewer, Application log, source `Touchdown` | 1000 started, 1001 finished, 1002 taking too long, 1003 did not finish, 1004 a policy answer could not be handed over or saved (without the reason the person gave) | Windows' normal rules | Kept |
| `Cert:\LocalMachine\My` | The device certificate. Intune puts it there, and Touchdown only uses it | Cannot use its key | Untouched |

`Status` is `Installed`, `completed`, `failed` or `skipped`. `InstalledBy` is `app` or `script`. The two logs start a new file at 5 MB and keep one older one. Touchdown does not encrypt its own files; that is left to disk encryption such as BitLocker.

**The separate Intune scripts**

| Location | Belongs to |
|---|---|
| `C:\Program Files\AutopilotDND` (`Disable-DND-Once.ps1`, `Dnd.dll`) | Do not disturb |
| `%LOCALAPPDATA%\AutopilotDND` (log and lock file) | Do not disturb |
| `HKCU\Software\AutopilotDND` | Do not disturb, progress per person |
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
2. The sender reads up to 200 at a time for each person, oldest first (`Read-TdDrop`). Links, files with more than one hard link and files over 16 KB are deleted.
3. The person is taken from **who owns the file**, not from what the file says. Windows can give an administrator's file to the Administrators group. Then it only counts for a person when it is their own setup, or when they are the only one signed in.
4. Only known event types and checklist items are accepted, and long text is cut. A bad note is deleted, and the audit log says `ignored`. The window cuts a policy answer before it writes it (300 characters of the wording, 500 of the reason), so its note always stays under 16 KB.
5. A note for a setup that belongs to someone else is ignored. So is a note from before IT reset the setup, but a policy answer from then still goes out under its old setup.
6. For a policy answer, the name, mode and wording must fit a checklist this computer has used (`Confirm-TdPolicy`). If they do not, the name starts with "Not confirmed:" and what the window said is kept.
7. The event gets a number and is saved in `Private\Queue` and in the logs (`Add-TdEvent`). For a policy answer the sender also writes down when it first picked the note up (`policy.collectedUtc`), by the computer's clock. What the note itself says about that is ignored. A late answer for an old setup always gets a higher number than the ones before it (`late.json`).

A note with a policy answer that cannot be handled is tried again and never thrown away. Other notes are, after a day.

**Limits.** A setup holds up to 2,000 events. Detailed log lines stop at 1,900, so they cannot push out the checklist. Three kinds still get through: what Windows says about pre-provisioning, a restart, and a part of the setup screen that failed. Health lines stop at 500 and download progress lines at 400 (`Test-TdLogRoom`), so at least 1,000 lines are left for what matters. Lines that are left out are not in the local logs either. One person has one setup for each reset by IT. When Windows does not say who the person is, at most 3 new setups start in 24 hours. A person can decline 20 times a day.

### 5.2 From the sender to the relay

`Send-TdQueue` posts up to 25 events at a time to `https://<relay>/events`, with the device certificate. The report also has the setup ID, start time, user name, computer name, serial number, Windows build, Touchdown version and list of items.

| Answer | What the sender does |
|---|---|
| Success | Deletes the sent files |
| `400`, not readable, or over the limit for policy records | Sends them one by one. A refused event that says how the setup is doing (started, a check, finished, a policy answer and so on) is set aside in `Held`, and the rest goes on. It is tried again right away, then after 5 minutes, up to an hour apart, and not anymore when newer news has replaced it. Detailed log lines, opened links and box clicks are deleted, but only when the relay takes an empty report right after it. When it refuses that too, nothing is deleted and everything waits. Both are in the audit log as `refused`. The sender does not clean up while something is set aside, for 7 days at most. |
| `409`, a report format this relay does not know yet | Keeps everything and tries again later. Update the relay. |
| A redirect | Never followed. Tried again like no answer. |
| Anything else, or no answer | Keeps them. Waits 5 seconds, then doubles the wait each time, up to 5 minutes. After `502`, `503`, `504` or 100 seconds without an answer the relay is probably starting, so for the first 15 minutes of such trouble a wait is a minute at most. Each wait is up to a fifth shorter by chance, so computers do not all try at the same moment. New notes from the window are tried at once. When the network was cut, see below. |

**When the network comes back.** After a report that got no answer at all, the sender checks every 15 to 20 seconds whether the relay's address takes a connection (`Test-TdNetBack`). It opens a TCP connection to the relay's own address and port (443), sends nothing, and closes it. That takes 1.5 seconds at most. When the address was out of reach and now takes a connection, the waiting reports go out within about 10 seconds, and the next wait is 20 seconds at most. So reports are on their way about half a minute after the network works again, not up to 5 minutes later. Whether the cable or Wi-Fi says it is connected does not matter.

- After an answer from the relay, also a "no" like `403` or `503`, there is no check. The normal wait counts.
- When the address takes connections but gives no good answer, nothing is sped up. The relay itself has the problem.
- The check goes straight to the relay, not through a proxy. Where only a proxy may go out, it never succeeds, and the normal wait counts. The same on a network with only IPv6.

**While the relay thinks.** Its first call after a start can take more than 30 seconds, so the sender waits 100 seconds for an answer. In that time it still reads what Windows tells about its events, saves those lines, and opens the window for somebody who reaches the desktop. They go out with the next report. It only looks there after a good first look, never the slow way, and not when reading the events hung last time. When a line comes in that cannot wait, like Reseal, it waits 30 seconds more at most and then sends again. The relay skips what it has already. Notes from the window, full looks and the online checklist wait until the answer is there.

Rounds of reports start at least 2 seconds apart. More lines waiting than fit in one report (25) follow right behind it.

The relay never answers `400` to something a newer Touchdown says that it does not know yet. An event type it does not know is kept in the log as a normal line. So update Azure first, and the script in Intune after that.

### 5.3 How the relay checks the computer

Azure requires a client certificate on the relay, but does not check who issued it. `Invoke-TdIngest` in `Relay\Modules\Touchdown.Relay\Touchdown.Relay.psm1` does that:

1. **Issued by Intune?** The certificate must be in date, meant for signing in, and lead back to a saved Intune root certificate. With no saved certificates, everyone is refused.
2. **Names a device?** The name on it must be an Intune device ID.
3. **Is it ours?** The relay looks that ID up in your Intune. The answer is remembered for 10 minutes, so a computer removed from Intune can still report for that long.
4. **Is the report well formed?** Size (60,000 characters), number of events (25) and items (30), types and times are checked, and text is cleaned. An event can have a part `raw`: what the log on the computer itself said (`log`, `provider`, `id`, `level`, `record`, `utc` (Windows' own time of the event, kept exactly as sent) and up to 1,000 characters of `text`, with its line breaks). A field that is not right is dropped, and never a reason to refuse the report.
5. **Is it within the daily limits?** See the table below.

| Answer | When |
|---|---|
| `403` | Steps 1 to 3 fail |
| `400` | Step 4 fails, or the limit for policy records is reached. Then only the answer waits on the computer |
| `409` | The report has a format this relay does not know yet |
| `503` | Intune or storage cannot be reached, another report for the same setup is still being handled, or another daily limit is reached. The computer keeps everything and tries again. |

**Limits for one computer in 24 hours**

| What | Limit | After that |
|---|---|---|
| New setups that send alerts | 10 | Later setups are saved, but start without an alert |
| New setups that are saved | 200 | The rest is dropped, except policy answers |
| Alerts | 30 | No more alerts |
| Alerts about policy answers | 10 | No more of these alerts |
| Policy records | 25 | `400`. The computer sends the rest, keeps only the answer, and tries it again up to an hour apart. |
| Events | 5,000 | `503`. All reports from that computer wait. |
| Reports with nothing new | 3,000, counted in memory | `503` for those reports. A report with news still gets in. A normal computer sends about 720. |

Certificate revocation lists are not checked. The Intune lookup does that job.

`/api/config` does steps 1 to 3 as well, so only your own computers get the online checklist.

#### Getting ready

The first report after a start is slow: PowerShell prepares every command at its first use, and the relay has no tokens and no connections. On the small server that took 32 to 55 seconds. So Azure asks for `/warm` during the start (`Relay\Warm`, `Touchdown.Warm.ps1`). The first call gets the tokens, reads the table, the queues and the list of alert places once, and takes a made-up report through the code. It writes nothing. Calls that come at the same time wait for it, up to 20 seconds, and later ones get OK right away. When something does not work, the log says so, the answer is still OK, and the first report does that part.

Azure's own warm-up trigger is not used, because it only runs when a server is added and not at a restart. `profile.ps1` is not used either: it runs at the first call, so a computer would wait for it. Any answer counts as ready for Azure, so this cannot stop a start.

Up to 16 calls run side by side. They are not made in advance: the first call that finds no free place makes one. Only the first one in the process is slow, because the others use what it prepared. They share their tokens.

**What is proven, and what is not.** The device ID is proven. The computer name and serial number come from Intune when Intune has them. **The user name, event times and results come from the computer.** A normal user cannot report as someone else, but a local administrator could. A policy record shows the reported name next to the primary user Intune has for the computer, and says whether they match. The alert about a policy answer has the line "Check the name" when they do not. Nothing else compares the two.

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
        ST["Storage, records, Log Analytics, Key Vault"]
        P["Pages"]
        G --> ST
        ST --> P
    end
    B["IT person's browser"]
    C["Teams, Slack or email"]
    W -->|"Boundary 1: drop folder. File owner checked, content checked"| S
    S -->|"Boundary 2: device certificate"| N
    N --> G
    B -->|"Boundary 3: Microsoft sign-in, only people you add"| P
    G -->|"Boundary 4: text from computers is made safe before posting"| C
```

A local administrator controls everything on their own computer, so boundary 1 does not hold against them.

---

## 6. In Azure

`Azure\Deploy-TouchdownRelay.ps1` builds everything from `Azure\azuredeploy.json`, creates the sign-in for the pages, gives the relay read access to Intune devices, and uploads the code. Setup runs it for you. `<suffix>` is 8 characters worked out from the subscription and resource group.

**When it runs again.** Azure sets back what a template leaves out, so the script first reads what is there and gives it back: the region, the log workspace, the kind and network limits of the storage accounts, the size of the server, the days that deleted files are kept, and the trusted Intune certificates. Tags on single resources and network limits of the Key Vault are not kept. App settings that somebody added by hand are named, and the script asks before they go. A retention rule that somebody locked is left out of the build, and the script never locks one.

**Role assignments.** Azure refuses a second assignment for the same app, role and place, also under another name. It also refuses to give an existing assignment to another app. So the script leaves out each one that is there already and is exactly the same. When it runs again, a missing one gets a new name, because the usual name can belong to an app that was removed. Old assignments of a removed app are counted and never removed. The script does take away what version 1.2 made unnecessary: the web app's access to the relay's storage, and the standing access that an older version gave the person running it, to the Key Vault and `touchdown-config`.

**A deleted Key Vault** keeps its name until its retention ends. The script asks before it brings the vault back, and stops if the answer is no. Azure does not bring back its role assignments, so the script makes them again.

**Access for the person at the keyboard.** Owner in Azure does not open files or secrets. When a script needs one, it gives your account that single right and no wider one (`Add-TdRight`), waits until it works, and takes it away at the end, also after an error. The assignment says "Touchdown: only while a script runs". If a script was stopped hard, such as by closing the window, the next script that needs such a right looks for it first and removes what is older than 4 hours. A newer one can belong to a script that still runs, so it only says that it is there, or uses it too and leaves it there. When the other script then takes it away, this one gets its own. Setup can wait for an answer for longer than 4 hours. If another script took its right away in the meantime, it is given again when it is needed. A right without a date stays, and the script says so. Setup's check reports what is left.

**How the script tells its own old rights from yours.** It only takes away three kinds:

1. *What an older template gave the person who deployed.* Those two assignments have a name that Azure works out from the resource group and the person. The template asks Azure for the same two names again (output `oldRights`), and only an assignment with exactly that name goes. One made in the portal has a random name, so it stays.
2. *What a script gave for a moment.* Only with the description above, and older than 4 hours, so a script that runs now keeps its own.
3. *What the web app's own identity had on the relay's storage account.* Two roles, only for that identity.

Nothing else is touched. Someone who has **Storage Blob Data Reader** on `policy-records`, for example to look up records for HR, keeps it.

**One sign-in.** The scripts use the Azure sign-in for Microsoft Graph too (`Azure\Touchdown.Graph.ps1`). There is no Graph module, no extra approval in Entra and no device code.

**Moving to version 1.2.** `access.json` and `alerts.json` are copied from `touchdown-config` to `touchdown-access`, before the new code is uploaded and once more after it, so a change somebody makes on the old page in between is taken along. The copy is never written over a list that somebody changed in the new place. When the new code runs, the old lists are made empty, with a dated copy in `history/` of `touchdown-config`. A note in `touchdown-access` (`moved/`) says that the move is complete. After that the old place is never read again, also when a list in the new place is deleted.

**The list of functions.** After an upload, the script waits until every function is listed. It asks Azure and the app itself, because Azure's own list can stay behind. Folders without `function.json`, such as `LiveView\Shared`, are uploaded but not expected in the list.

**The pages first, then the relay.** Alerts of the new relay link to `/live?run=`, which only the new pages know. So the script uploads the web app first. It waits until Azure lists every new function, the new copy of the app has started, `/live` answers with the sign-in, and Azure says the app runs. It waits 12 minutes at most for the list and 12 minutes for the rest. This also keeps the two apps from starting their new code at the same time, which can be too much for a small server. Only the uploads go one after the other. Before them the build can change settings of both apps, and then Azure starts both again at once. If it does not happen, the script stops before the relay and says so. The old relay then goes on, and its links to `/board` work with old and new pages. With `-Package`, a pair from before `/live` was the page goes the other way around.

**The new copy, not the old one.** While a new copy of an app starts, Azure lets the old one answer. So an answer does not prove that the new code runs. After each upload the script reads Azure's own log of that app (`Get-TdContainerLog`) and waits for "Site started." of a copy with the new code. It goes by the deployment version in that log and by when the copy was made, because a changed setting also starts a copy, and that one can still have the old code. Times are compared with Azure's clock, from its answers, and not with the clock of this computer.

- **Azure breaks off a start:** it tries again by itself. The script says so once and goes on waiting.
- **Azure breaks off a start after the new copy had started:** the script looks once more at the end, says that the new copy did not stay up, and does not say "Done".
- **No new copy after 12 minutes:** the script says that the old version still answers. For the live view it stops before the relay. For the relay it leaves the old lists alone, does not say "Done", and asks you to run it again.
- **The log cannot be read**, which happens for some minutes after an update, or has no line the script knows, or does not say enough: the script waits until the apps answer, as before, and warns that it could not be confirmed that the new code runs. It stops waiting for the log after 5 minutes without one. It only says that the old version still answers when it saw a "Site started." in the log. So no update stops because Microsoft changed the words. A first installation never stops because of the log.

`-Package` does the same. It changes the version setting before the upload, so no other copy has to start after it. When it puts back a pair from before `/live`, it stops before the pages if the relay still runs its newer code. One new copy of an app is enough for the script: with more than one server behind the plan, the others can follow a little later.

**How long it can take.** Mostly some minutes for each app. At worst, each app can take 12 minutes for the list of functions, and 12 minutes for the new copy and its answer. With the build before it and the last look, that can be about an hour.

That the deployment version changes with every upload is what we saw, not something Microsoft promises.

**When it says it is done.** At the end the script waits until both apps really answer, for 12 minutes at most. If they do not, it says "Built, but not everything answers yet" and what to do. "Both answer, with the new code" means that Azure's log showed the new copy of both. With Digital signage on a TV turned on, it then checks from outside that only those three addresses are open. When that check fails or cannot be done, the script switches the TVs off again by itself and says so. It also does that when it stops halfway.

**Which sign-in app is yours.** Once the web app has one, the script finds it by its client ID. Before that it goes by the name `Touchdown live view`, and stops when two apps have that name, when that app has a secret or a certificate, or when it has a reply address that belongs to no Touchdown you can see. `-SignInAppId` says which one is right.

**Versions.** `VERSION` holds the number of the release. Both apps know it as `TOUCHDOWN_VERSION`. Azure has that setting before the new code, so after an update that stopped halfway it can be ahead. So the file also goes into the package, and the relay writes "Running Touchdown 1.4.0." in its log, at a start and every 15 minutes. `-Check` reads that line and warns when it differs from the setting. It says "could not be confirmed" when there is no line from after the last start, as with an older relay or in the first minutes. It looks at the relay only, not at the pages. No answer to a computer has the version in it. Each upload is kept in `Output\Deployed\<version>_<date>_<time>`, and `-Package` puts one back. The last three stay, and always the newest one of another version, so that repairing a few times does not push out the way back. Setup gives the script for Intune the version of the release. When only the checklist is different, the last number goes up by one. `builtin.json` remembers which release its script was made from (`x-ms-meta-release`).

### 6.1 What the relay does with a report

1. Compares it with the saved setup and keeps only events with a new number. A report without events writes only what changed.
2. Saves a policy record for each policy answer.
3. Looks up the group tag and the approximate location, when they are not known yet. If that fails, the report goes on without them. This comes before the alerts, so the first alert can have the tag already.
4. Saves the setup in the `Runs` table, but only if nobody else changed it in the meantime.
5. Puts the new events in the history queue. When the group tag was just found, its line goes there too.
6. Puts one alert for each matching alert place in the alert queue. When the list of places could not be read, one alert goes in without a place and is split later. If that fails halfway, only the places that did not get it are tried again. After 10 declines from one computer in 24 hours, more declines send no alert. An accept still does. "Policy accepted" can wait 10 minutes first, see [alerts](#62-alerts).
7. Saves a mark of how far the queues got.
8. If instant updates are on, tells the open Live pages. If that fails, nothing else is held up.

If it stops halfway, the computer sends the report again and the relay carries on from the mark. Something can be repeated, but should not be lost.

- **History function** (`Relay\History`) writes the events to Log Analytics.
- **Notify function** (`Relay\Notify`) looks up the alert place, reads its link from Key Vault, sends the alert, and records in the history that it was sent.
- **TestAlert function** (`Relay\TestAlert`) does the same for a test from the Configurator. It never tries again: a late or double test only confuses.
- **Watch function** (`Relay\Watch`) writes the running version in the log and then does three things. When one fails, the others still go on.
  1. It fills the row `relay/trouble`: what is in the two `-poison` queues, when the last report came in, how many reports were refused since the last turn and why, how many alerts were dropped in the last day, and when the first trusted Intune certificate ends. Reports fill part of this row too, at most once a minute. `/live/data` sends it as `trouble`, and the version of Touchdown as `version`.
  2. It looks for setups that went quiet. See [alerts](#62-alerts).
  3. It removes up to 100 old setups. One whose last mark was never saved goes after twice the time.
- **Report function** (`Relay\Report`) queues the daily summary when it is due. See [the daily summary](#the-daily-summary).

#### Site and "Imaged at"

The code is in `Relay\Modules\Touchdown.Relay\Touchdown.Sites.ps1`.

| What | Where it comes from | Tried again |
|---|---|---|
| Group tag | The Autopilot devices in Intune, by the serial number Intune has. Only an exact serial number counts. Two computers with the same number and different tags: no tag | Every 5 minutes at most, for 24 hours |
| Approximate location | The public internet address of the report, looked up by Azure in the `touchdown-logs` workspace | Every 5 minutes at most, for the first hour |

- **The site** is the group tag. Without a tag it is the approximate location. It is worked out when the page asks, so a tag that is found later still wins. The group tag that a computer says about itself is shown with its details, but never decides the site.
- **An answer is final.** A computer that is taken home keeps the location where its setup began. Changing a group tag in Intune counts for the next setup.
- **How the location is found.** The relay asks its log workspace `geo_info_from_ip_address`. Microsoft uses MaxMind GeoLite2 data for that. No other company sees the address. Addresses inside a network are not asked.
- **It never holds up a report for long.** One lookup gets 3 seconds. If the relay is not allowed to look something up, it writes one warning and rests for 10 minutes.
- **In the `Runs` table:** `GroupTag`, `TagUtc` (when the tag was found), `ImagedAt` and `LookedUtc`. The location is not in alerts, policy records, the daily summary or the history. The group tag is in alerts and the daily summary, and has one line in the history. It is not in policy records.
- **One line in the log.** When the relay first knows the tag, the log of the setup says `Group tag: Austin-STD.` or `No group tag in Intune.` It is there once for each setup. Live and **Download log** make the line from `GroupTag` and `TagUtc`, so it is never saved between the lines of the computer. `TouchdownEvents_CL` gets it once, as an `info` event with number 0. If that fails, only a warning is written. A setup whose tag was found before this line existed does not get it. Two computers with the same serial number and different tags also give `No group tag in Intune.`

### 6.2 Alerts

| Type | Title | When it goes out |
|---|---|---|
| `started` | Autopilot enrollment started | With the first `setup` event, during Autopilot. At the desktop when there was none |
| `provisioned` | Pre-provisioning completed | During Autopilot pre-provisioning, when Windows shows the green screen. Nobody has signed in yet |
| `continued` | Setup resumed | The first time a computer starts after Reseal, or at the latest when its person reaches the desktop |
| `completed` | Ready to work, or Finished with problems | With `done`, when the person finishes or closes the window |
| `overdue` | Running late | Right away |
| `failed` | Setup failed, or Pre-provisioning failed | Right away |
| `quiet` | No contact | When the relay did not hear from the computer for 30 minutes, for 60 minutes when all its apps are there and somebody signed in or it was switched on again, or for a day after the person closed the window |
| `accepted`, `declined` | Policy accepted, Policy declined | Right away. `accepted` can wait 10 minutes, see below |

These names are in one list, `$script:TypeNames` in `Touchdown.Messages.ps1`. To rename one, change it there. The Configurator and Live have a copy, and the tests fail until those say the same. The daily summary uses them for its results. Live and Metrics use the same names for a status that means the same: Running late, No contact, Setup failed, Ready to work, Finished with problems and Policy declined. A test compares them.

**Finished with problems.** "Ready to work" is only for a setup where nothing is wrong. Otherwise the same alert has the title "Finished with problems", in amber, with what is wrong on the first lines and "Do this". It counts as a problem when:

- an item on the checklist is not done, also an optional one that is still installing,
- an app did not install, or a script failed,
- TPM, Secure Boot or BitLocker is off. BitLocker that is still encrypting is fine, and so is a protection that is not on yet. The alert still shows both, like "BitLocker not on yet",
- the policy has to be answered (`accept.mustAnswer`) and is not accepted.

What nobody knows is not a problem. The alert then leaves that line out.

This is decided once, in the report with `done`, and kept on the row: `Finish` is `ready` or `problems`. Live, Metrics and the daily summary read the same word. It goes to every place that gets "Ready to work", and also to a place that gets `failed` but not `completed`. An admin's own title and wording for `completed` are not used for it, because they say that the computer is ready.

When everything is right later, "Ready to work" goes out once, to every place that got "Finished with problems". So a place with only `failed` also hears that it is solved. `ReadySeq` is the number of the event it belongs to. There is never a third alert about the finish. If the daily limit stopped "Ready to work", it can still go out with a later event. 

What makes it right can be any line after `done`: an item that is done, an app that finished installing or that Intune now skips, a script that worked, BitLocker, or the answer to the policy. The relay looks at the facts again with each report. The setup stays finished, and what goes wrong after "Ready to work" sends nothing. What the computer says in its last line about this, like "Everything that was still open is right now", decides nothing. An item that only the person's own window can see, like OneDrive, cannot be followed after the window closed. Such a setup stays "Finished with problems".

Each alert place picks its types. `provisioned`, `continued`, `declined` and `quiet` must be asked for. New places get `provisioned` and `continued` with every choice that has start and finish in it, and `quiet` with every choice that has problems in it. A place that was saved before one of these existed does not get it until an admin turns it on in the Configurator.

The list of places is in `alerts.json`, in the container `touchdown-access`, and is remembered for 5 minutes. A link is read from Key Vault for every alert, so a new one works right away. If the list or a link cannot be read, the report is still accepted and the alerts wait in the queue.

**Pre-provisioning completed.** This is for the technician part of Autopilot, which ends with the green screen and the button Reseal. Windows itself says how it goes, and the relay goes by that (`Step-TdWindowsPre`). It knows those lines by their mark, like `win:pre:done`, not by their words:

| What | Decided by |
|---|---|
| Began | `win:pre:started`. All durations count from there, not from when Touchdown arrived. A time of more than 4 hours earlier is not used: the clock was wrong then |
| Done | `win:pre:done`, at the time in that line. If it is missing, Reseal itself: that button is only on the green screen |
| Failed | `win:pre:failed`. The `failed` alert goes out with the title **Pre-provisioning failed** and Windows' reason, and the computer goes under Needs attention. A new try takes it back: `win:pre:started`, or `win:pre:again` when only a part of the setup screen starts again. The setup is then in progress again. The failure stays in the log and in the number of tries |
| Resealed | `win:pre:resealed` |
| Resumed | The first start after Reseal. A restart before it does not count. Without a line about the restart: the first line that only comes when account setup runs (started, finished, or a count of its apps). If the line about Reseal is missing, a start after the green screen is enough for "No contact" |
| Switched off for | From Reseal to that start, both from Windows |
| Once more | `win:pre:started` with a later time than the green screen. Durations, tries and the two alerts start again from there. The log stays. Lines that are older than this start count for nothing. When both rounds come in one report, only the second one gets the alert |

The marks count only until somebody signs in at the desktop, and not at all when the person was known before the first one. The same mark twice counts once. If the clock of the computer is set right in between, by more than 2 minutes, the relay moves the times it has along with it (`Move-TdPreClock`), so before and after can be compared. The row keeps all this in `PreJson`, and the number of the line that sent a failure in `PreFailedSeq`. As soon as one of started, done, failed or resealed came, everything below about two lines no longer decides anything.

**The backup.** An older Touchdown on the computer does not send these lines, and sometimes the log cannot be read. Then the relay works it out from two lines, and Live says "worked out by Touchdown". Version 1.1.9 on the computer is enough for that:

- `All 4 of 4 apps are installed. Device setup is done.`
- `Setup screen, device setup: Apps (4 of 4 installed).` or `Intune says the setup screens are finished.`, whichever comes first. The line of Intune can come up to a minute later

The alert goes out with the last of the two, once for each setup. They can come in any order and in different reports. None goes out when:

- the setup has a person. In a normal Autopilot the computer knows who signed in from the start, and sends the name with every report. After pre-provisioning it looks for the name until somebody signs in on the setup screen. It then says `Somebody signed in to Windows setup.` once, without the name in that line, and sends the name with every report from there on,
- someone has signed in at the desktop, or Intune says that it installs the apps for the person,
- only one of the two came, for example because an app is missing,
- the first of the two came before the relay was updated.

A restart in the middle of setup does not stop the alert. The computer says only once that all the apps are installed, so the relay keeps that line. The two lines may also be hours apart, as long as the computer is on: Windows can go on with apps that are not on the checklist. A computer that is on sends a health line every 30 minutes at least, for the first days.

**Off in between (backup only).** A computer can go off or to sleep with only one of the two lines sent, and be quiet for more than 40 minutes by its own clock. The alert then goes out as soon as the other line comes, if nobody has signed in by then. The relay cannot tell whether the computer was already resealed: a resealed one repeats Intune's line about 3 minutes after it starts, before anyone signs in. So this alert says `If the green screen is showing, press Reseal. Then hand it over.` The time it was off is not part of the duration.

A computer cannot ask for this alert by name. The row of the setup keeps `apps`, `screens`, `done` or `person` in `Provisioned`, with ` late` behind it when the computer was off in between, and the number of the line that sent the alert in `ProvisionedSeq`. Self-deploying mode has no person either, so there the alert goes out too, although there is nothing to reseal.

**Setup resumed.** After Reseal the computer is off, often for days. The alert goes out once, with the first of these two after `ProvisionedSeq`: the line `The computer restarted at ...`, or the event `started`. A setup without "Pre-provisioning completed" never sends it. When both come in one report, both alerts go out, in that order. With Windows' own lines only a start after Reseal counts. Without them, a computer that is restarted before it is resealed uses up this alert.

The row keeps `ProvisionedUtc`, `ContinuedSeq` and `AwayMinutes`. When Windows said when Reseal was pressed, that is exact. Otherwise it is the time without a line just before the computer came back. It is not the longest one between the two alerts, because a long log loses its older health lines and that leaves holes. When it came back with `started`, it is the last silence of 10 minutes or more. That time is taken off the duration in later alerts and in the daily summary.

**No contact.** Only the relay's own timer can ask for it, never a computer. It looks every 15 minutes, for up to 50 setups at a time. Each setup gets this alert once. None goes out for:

- a computer that has all its apps and waits in its box: nobody signed in, and it was not switched on again. After that, the alert comes after 60 minutes of silence,
- a computer that said before that it stops sending on purpose, because nobody signs in (an `info` line with the ItemId `quiet-on-purpose` during device setup), when the relay can believe it: nobody is known, and it first heard of the setup at least `giveUpHours` and 24 hours ago. The row keeps that in `QuietOnPurpose` until anything new comes,
- a computer where Windows said that pre-provisioning failed: that alert went out already,
- a setup that was replaced,
- a setup that has been quiet for more than 3 days,
- any setup in the first turn after the relay itself was away.

The row of the setup keeps `asked`, `sending`, `sent` or `skipped` in `QuietAlert`. When something stops halfway, it is tried again after an hour.

**Policy accepted, next to Ready to work.** "Ready to work" has the answer in it and usually follows within seconds. So at a place that gets both, "Policy accepted" is queued right away but stays hidden for 10 minutes. It is then left out only when the row of the setup says that "Ready to work" or "Finished with problems", with this answer in it, was queued for that same place (`ReadyTo` has the places, `ToldRecord` the number of the answer), and the place still shows the policy line. The same happens when the answer comes after "Finished with problems" and was the only thing missing: a place that gets the finish hears only "Ready to work". It also happens when the window closes first and the answer is in the same report. In every other case it is sent, also when the row cannot be read. It does not wait when:

- the place does not get "Ready to work", or hides the policy line,
- "Ready to work" went out before the answer,
- the person is not the primary user in Intune, because only this alert says so.

When the window stays open for more than 10 minutes after the answer, both alerts arrive. "Policy declined" never waits.

**Links.** A link must start with `https` and point to Teams workflows or Slack. This is checked when it is saved and again before each alert. The relay does not follow a redirect.

**When Teams, Slack or email does not take an alert,** it depends on what they answer:

| Answer | What happens |
|---|---|
| Too busy (HTTP 429) | It waits as long as they ask, or 1 minute when they do not say |
| Down (HTTP 408, 500 or 503), or no connection could be made | It waits 1, 2, 4 and 8 minutes, and then 15 minutes each time |
| Not clear (HTTP 502 or 504, or the connection ended while waiting) | The alert can be there already. It is tried again after 5 minutes and after 1 hour. After that it is not sent again, but counted as dropped, and Live says so |
| Refused (HTTP 400, 403, 404 and others) | The queue tries 8 times, about 15 minutes in all. Then it is kept apart for 7 days, and Live says so |

An alert that waited more than 10 minutes this way says first when it happened: "Delayed: this happened at 9:14 AM", with the date when that was another day. When "Finished with problems" comes late and the computer is ready by then, the same line says so. No place can hide it.

**When Azure stops the relay while it sends an alert,** that alert is not lost. Azure keeps its message hidden for 10 minutes and then gives it out again. That time cannot be changed. The alert then has the same "Delayed" line. Two things can go wrong:

- **Another order.** Alerts are sent on their own and do not wait for each other. So "Autopilot enrollment started" can arrive after "Pre-provisioning completed".
- **Twice.** When the stop came after Teams, Slack or the mailbox took the alert, but before the queue heard of it, it is sent again. That is a very short moment.

Waiting does not count as a failed try. After 6 days in total it does, because the queue keeps nothing longer than 7 days. This holds for every alert, also one that has the answer to the policy in it. The answer itself is always safe in the records.

When an alert can be queued for one place and not for another, only the other one is tried again. An alert whose place has no link, or one that is not allowed, is not sent. It is counted, and Live says so. A test is never sent later and never counted.

**Setups from before `alerts.json`** have the whole list in one secret, `touchdown-webhooks`. The relay uses it until `alerts.json` exists, and never after that. The same rules count for those links. `Deploy-TouchdownRelay.ps1` moves the list once: first the links, then the file. If one place cannot be moved, nothing is moved, and the script says which place and why. The old secret stays where it is.

**What an alert looks like.** All have the same short layout: a title that says what happened to which computer, the person when known, then the model, serial number and group tag on one line. After that comes one "Label: value" line for each thing that helps somebody act, and the links **Live**, **Intune** and **Record**. There are no emoji or other marks in an alert: the words say what is wrong, and a test checks every kind in every channel. Only the color of the title in Teams and email shows how urgent it is. Wording that an admin or a person typed is not changed.

| Alert | Lines |
|---|---|
| Finished with problems | What is wrong first: Policy (when it has to be accepted), Apps, After sign-in, Scripts and Security. Then Do this, Took, and what went well |
| Ready to work | Took, Apps, After sign-in, Scripts, Security and Policy. Each line says how many went well, like "Apps: 3 of 3 installed", and names only what failed or is still open. A line with something wrong comes first |
| Autopilot enrollment started | Started, and Windows |
| Pre-provisioning completed | Next (press Reseal, then hand it over), Took, Apps, Scripts and Security |
| Pre-provisioning failed | Why (the reason from Windows), Try, Do this, then Apps, Scripts and Security when something is wrong there |
| Setup resumed | Switched off for. "Person: Nobody signed in yet" when nobody is known |
| Setup failed, Running late | Why (the first 3 apps that failed), Try, Still open, Do this, then Apps, After sign-in, Scripts and Security when something is wrong there. Running late also has So far |
| No contact | Last heard, Do this, and the same lines when something is wrong |
| Policy accepted | Policy and Accepted |
| Policy declined | Reason, Do this, and Times declined when it was more than once |

- A line without content is left out.
- "Try: 2" means that the same setup failed before. For pre-provisioning it counts the red screens, and only a new start of Windows' setup makes a new try. The row keeps the count in `Tries`, so it does not depend on old log lines. "Right away" means in less than a minute.
- The title, the first text a phone shows and the subject of an email never have the name of a person in them. When an admin put `{user}`, `{email}` or `{reason}` in a title of their own, those places get the normal title instead. In Teams and Slack, the alert itself does show a name from such a title. The Configurator says so when it shows one.
- In the subject of an email and the line a phone shows from Slack, the computer comes first: "PC-0001: Ready to work". So a phone cannot cut off its name.
- An email begins with a fixed line without a name, long enough for what a phone shows on its lock screen.
- The group tag is the one from Intune. If Intune has none, or it is not known yet, it is what the computer said about itself. If nobody knows it, it is left out. The relay looks it up before it makes the first alert. If that lookup fails, that alert goes out without it, and later alerts have it once it is found.
- "Check the name" appears when the person is not the primary user in Intune. That is normal on a shared computer.
- A place can hide lines: apps, after sign-in, scripts, security, policy, timing or computer. Lines with something wrong always stay, and so do the title, the person, "Why", "Still open", "Last heard", "Do this" and "Next".
- Log lines are not in an alert. They are on Live.

**Which line an item is in.** The relay uses `group` (`app`, `person` or `security`) when a report has it for an item. Computers do not send it yet. Until then, an item with the word "security" in its name counts as security, an item that device setup waits for is an app, and so is one that reports a version or says it is not installed. The rest are steps after sign-in.

**Without technical details.** A place set up that way gets no model, serial number, group tag, Windows version, scripts, security, errors, reasons, logs or link to Intune. It also does not see why a policy was declined. "Ready to work" never says why or how often a policy was declined, at any place. The exact policy wording and its fingerprint are only in the record. Teams, Slack and email all show the same lines.

You can change the title and wording with `messages` in the online checklist. Email goes out through Microsoft Graph from one mailbox. `Azure\Set-TouchdownMailbox.ps1` gives the relay that right in Exchange, for that mailbox only.

#### The report

One email every day, every week or every month, with each computer that was set up. Only email places with `daily` in their types get it. Nobody gets it without asking. To set it up, open **Alerts** in the Configurator, choose **Add an email** or **Edit**, then **Send a report**. When it comes and what is in it is on the place, as `report` in `alerts.json`:

| Field | Values |
|---|---|
| `every` | `day`, `week` or `month` |
| `day` | 1 to 7, Monday is 1. Only for a week |
| `hour` | 0 to 23, in the relay's time zone (`TOUCHDOWN_TIMEZONE`) |
| `format` | `html`, `xlsx`, `csv` or `pdf` |
| `leaveOut` | `person`, `policy`, `reason`, `serial`, `model`, `windows`, `groupTag` |

- **Which computers:** each one where something happened in those days, once, with its newest setup. A week is the 7 days before the day it comes. A monthly report comes on the 1st and has the whole month before. The status is the one at the moment the report is made.
- **More than one schedule:** each email place has its own. For example, one place sends the help desk a report every Monday, and another sends a manager one every month. Each place remembers on its own what it sent.
- **Whole months:** setups are kept for 30 days by default (`-RunDays`). On the 1st, the first setups of the month before can be gone already: up to two days of a month with 31 days, and the first hours of one with 30. A report that comes late has less. The report says so. With `-RunDays 35` a month that comes on time is complete.
- **Columns:** computer, status, reason, person, started, finished, duration, serial number, model, Windows version, group tag, and the policy answer with its date and the file name of its record. The status is one of five: In progress, Pre-provisioned, Finished, Needs attention or Failed. It comes from `Get-TdRunStatus`, and the reason says what exactly it is: no contact, running late, policy declined, or the app that failed. The words are in one table, `$script:ReportStatus` in `Touchdown.ReportFile.ps1`.
- **On top:** how many, the success rate, the typical duration (the median) and the most common failure. The success rate is the part of the computers that ended which is finished without a problem. A computer that is only late or silent is not a failure.
- **Formats:** with `html` the list is in the email itself. With the others, the email has only the numbers and the file is attached. Touchdown writes Excel and PDF files with its own code, without a library or a browser. The PDF has the letters of Western Europe, others are simplified, and then it says so. A report has at most 5,000 computers.
- **Nothing happened:** a weekly report still comes and says so. A daily one does not, unless `TOUCHDOWN_REPORT_QUIET` is on.
- **Download now** makes the same file for the admin who asks, with the last 7 days or yesterday. For a month it is the last 30 days. **Send the report** asks the relay to send it to the saved people. The next one still comes on its day.
- **Code:** `Touchdown.Report.ps1` decides when and sends. `Touchdown.ReportFile.ps1` makes the rows and the files. `Dev\New-SampleReports.ps1` makes one of each with made-up computers.

It is sent once, in the same way as [the daily summary](#the-daily-summary). After a stop, a weekly report catches up at most 3 weeks, and not further back than setups are kept. A monthly one only sends the newest month. When the day or the rhythm changes, a period that was sent is not sent again.

**Going back to an older version.** A relay from before this does not know `report`, and refuses a place that has it. One that knows only days and weeks refuses `month`. Turn the report off at each email place first, then go back.

**The mailbox.** The relay sends with its own identity in Azure. Exchange accepts that like any other app, so there is no app registration and no secret. `Azure\Set-TouchdownMailbox.ps1` gives it the role `Application Mail.Send` for one mailbox, and `-Remove` takes everything away again. The line to run, with your own IDs, is in the Configurator. The relay reads them from its own sign-in and writes them in one row (`relay`, `mail`) of the `Runs` table. They are not secret.

#### The daily summary

An email place from before the report keeps its daily summary the way it was, until somebody changes the report of that place in the Configurator. This is that older email: one every morning about the setups of the day before. A new place from `Azure\Add-TouchdownAlerts.ps1` starts with it too. The code is in `Relay\Modules\Touchdown.Relay\Touchdown.Report.ps1`.

- **When:** at 7 AM in the relay's time zone (`TOUCHDOWN_TIMEZONE`, the same as for every other alert). Set another hour with `-ReportHour` in the deploy script (`TOUCHDOWN_REPORT_HOUR`). A new place gets its first one at the next 7 AM.
- **What:** the totals, then each setup: person, computer, serial number, group tag, model, Windows version, start, finish, duration, result, apps that failed and are still not there and why (the same ones an alert would name), and the policy answer with its time, record number and file name. Setups that need somebody come first. The same rows are attached as a CSV file. A place without technical details gets no serial number, group tag, model, Windows version, app errors or link to Live. The reason for declining is never in it.
- **Which setups:** the ones where something happened that day: heard from for the first time, a new state, finished, or a policy answer. This goes by the relay's clock (`FirstSeenUtc`, `ChangedUtc` and `ChangeTimes` in the `Runs` table), so a wrong clock or a report that came a day late does not hide a setup. `ChangeTimes` has one time for each day something changed, up to 31 days, so a setup that changes again before 7 AM is still in the email about yesterday. A setup that takes two days can be in two emails. The result is the one at the moment the email is made.
- **Results:** the same states as on Live, in the words of the alerts: "Ready to work", "Finished with problems" (with what is still open, and counted as finished), "Running late", "Setup failed". When everything is done but the person declined, it says "Policy declined" and counts as needing attention. Without an answer it says "Waiting for the policy" and counts as in progress.
- **No setups:** no email. `-ReportWhenQuiet` sends one that says so.
- **Large days:** the email shows about 90 KB of rows, and the file has up to 2 MB. The email says when something was left out. Looking in the logs for failed apps stops after 3 minutes.

**Once only.** A small row for each place in the `Runs` table (`relay`, `daily-...`) says which day was last and how it went. The relay claims the day there just before it sends, and only one copy of the relay can. After the claim:

| What Exchange or the network says | What happens |
|---|---|
| Accepted | Done |
| Refused, too busy (503), or no connection was made | The email did not leave. The queue tries 8 times, and the timer brings it back up to two more times. That is a little over 2 hours. |
| A timeout, another server error, or the relay stopped while sending | Nobody can tell whether it left. It is not sent again, and the app log says so. |

If the relay was down at 7 AM, the email goes out within 15 minutes after it is back. Up to 7 missed days are sent, the oldest first, one every 15 minutes. After a longer stop it starts again with the newest day. When a place is switched off, its row says `off` within 15 minutes. Switched on again, it gets only the last day, and not when that one was already sent.

**By hand.** `Azure\Send-TouchdownReport.ps1` sends any day to one email place now. It asks the relay through Azure, the same way as a test alert, so a computer cannot do this. It always sends something, and the next morning's email still comes. `-Day 2026-12-27` picks another day, and `-Name <place>` a place when there is more than one. It goes back as far as setups are kept, 30 days by default.

### 6.3 Policy records

Each accept or decline becomes two files in the `policy-records` container: a page to print (`.html`) and the same facts as data (`.json`). The code is in `Relay\Modules\Touchdown.Relay\Touchdown.Records.ps1`.

- **What is in it:** who answered, the primary user Intune has, the computer and its certificate, when the relay received it and how far off the computer's clock was, when the sender on the computer picked it up ("Received by the computer's own service"), the policy that was shown, and the answer with any reason.
- **Which policy:** the wording is matched by its SHA-256 fingerprint with the online checklist or an older copy of it. For a document behind a link, the record can point to the copy you uploaded.
- **Once only:** the same answer always gets the same number, so sending it twice does not make a second record.
- **Protection:** the relay can add records but not change or delete them. Azure also blocks changes for 365 days by default. **That rule is not locked,** so someone with enough rights in Azure can shorten or remove it.

A record proves which computer sent the answer. It does not prove who was sitting at it.

**Finding records.** `Azure\Get-TouchdownRecord.ps1` finds records by number, person, computer, serial number or date, and can download both files. It only reads, and needs the role `Storage Blob Data Reader` on the container `policy-records`. Being Owner is not enough. For example: `.\Azure\Get-TouchdownRecord.ps1 -StorageName <records account> -Person sam@contoso.example -Save C:\Records`. Without `-Save` it only shows a list. By number it opens one file. For anything else it lists the names, which takes one request for each 5,000 files, and then opens every record from the days asked for, one at a time. Expect about a minute for a thousand records, and 10 minutes or more for ten thousand. That is an estimate, not a measurement.

If that becomes too slow, the fix is an index: a small table with one row per record (number, person, computer, serial number, time), written by the relay next to each record. It is not built. Until then the history can help: `TouchdownEvents_CL` has the record number, person, computer and serial number of each `accepted` and `declined` event for as long as the history is kept.

### 6.4 Every Azure resource

| Resource | Name | Purpose |
|---|---|---|
| Resource group | `rg-touchdown` by default | Holds everything below |
| Storage account | `touchdown<suffix>` | Live status and queues. The relay also uses it to run. Storage keys and public blobs are off. |
| Storage account | `touchdownlive<suffix>` | What the web app needs to run, and the container `touchdown-tv` with the TVs for Digital signage. Holds no setups and no records. Storage keys and public blobs are off. |
| Table | `Runs` | One row per setup: current state plus recent log lines. Each line has the time the relay got it (`gotUtc`) and, when the computer sent it, `raw`. Device setup and the desktop each have a log of at most 1,000 lines and about 180,000 characters. When a log gets too big, `raw` and `gotUtc` of the oldest ordinary lines go first, then older health lines, then `raw` of the lines that matter most (the red screen, and what the log calls Critical or Error), and then the oldest lines. With more than 1,000 lines, older health lines go first, then the oldest lines. Removed after 30 days without news (`-RunDays`). Unfinished setups stay 365 days, unless the same computer was set up again after it: then they go after 30 days too, and before the setup that took their place. That includes setups where everything is done but the policy is still open or declined, or the window was never closed. A few small rows for the daily limits, the daily summary and the health of Touchdown (`relay/trouble`) are never removed. Five small columns, `Provisioned`, `ProvisionedSeq`, `ProvisionedUtc`, `ContinuedSeq` and `AwayMinutes`, are for the alerts "Pre-provisioning completed" and "Setup resumed". `Finish` says how it finished (`ready` or `problems`), and `ReadySeq` which event "Ready to work" belongs to. `ReadyTo` says which alert places got the answer to the policy with one of those two alerts, and `ToldRecord` which answer. `Tries` counts the failed tries. Two are for the pages: `Account` (empty, `running` or `done`: the account part of Windows' setup screen) and `StatsJson` (when each part began and ended, which items were ever late, whether the setup was ever overdue or failed, and for up to 40 apps the install time and whether it failed). They go when the setup goes. |
| Queue | `touchdown-history` | Events waiting for Log Analytics |
| Queue | `touchdown-notify` | Alerts waiting for Teams, Slack or email |
| Queue | `touchdown-test` | Tests asked for in the Configurator |
| Queues | `touchdown-history-poison`, `touchdown-notify-poison` | Made by Azure when something fails 8 times |
| Storage account | `touchdownrec<suffix>` | The records account, kept apart from the ones the apps run from. Older versions of files are kept. Deleted files and containers can be brought back for 30 days |
| Container | `touchdown-config` | The online checklist (`touchdown.json`), older copies in `history/`, the built-in checklist to compare with (`builtin.json`), and uploaded policy documents in `policies/`. After an update from before 1.2.0, `history/` also has the old access list and alert places. Nothing reads them |
| Container | `touchdown-access` | Who may do what (`access.json`), where alerts go (`alerts.json`, without the links), and a copy of both from before each change in `history/`. `moved/` says that the move from before 1.2.0 is complete |
| Container | `policy-records` | The policy records, by year and month |
| Log Analytics workspace | `touchdown-logs` | History and app logs. App logs are kept 30 days by default. A later deployment keeps your own number of days and daily limit. |
| Log Analytics table | `TouchdownEvents_CL` | Every event. Kept 365 days by default. |
| Data collection rule | `touchdown-events` | The way in to that table |
| Key Vault | `touchdown-<suffix>` | Secrets. Deleted ones can be brought back for 30 days. |
| SignalR (optional) | `touchdown-signalr-<suffix>` | Instant updates for Live. Off by default. See [Instant-Updates.md](Instant-Updates.md). |
| Secrets | `alert-<id>` | The link of one Teams or Slack place. Written by the Configurator, Setup, `Add-TouchdownAlerts.ps1` or `Set-TouchdownWebhook.ps1`. Says `removed` after the place is removed |
| Secret | `touchdown-webhooks` | Only in setups from before `alerts.json`: the whole list with its links. Not used after the move |
| App Service plan | `touchdown-plan` | The Linux server both apps share. Basic (B1) by default. A later deployment keeps the size you chose. |
| Function app | `touchdown-relay-<suffix>` | The relay. Client certificate required. |
| Function app | `touchdown-live-<suffix>` | The web app. Microsoft sign-in required. |
| Sign-in settings | On the web app | Sends people to Microsoft sign-in |
| Publishing policies | On both apps | Turn off user name and password uploads |
| Diagnostic settings | `to-logs`, on both apps | Send app logs to `touchdown-logs`. The relay leaves out what Azure's own storage library says about every look at a queue (`"Azure": "Warning"` in `Relay/host.json`). That was about 95 of every 100 MB, and Azure charges for logs by size. Its warnings and errors stay in. What the sign-in library says (`"Azure.Identity": "Information"`) stays too, so a token that could not be renewed can be found. To get the other lines back for a while, for support: add the setting `AzureFunctionsJobHost__logging__logLevel__Azure` with the value `Information` to the relay, and take it away afterwards. Each time the relay starts again. A deployment takes it away too |
| Role assignments | 16, or 18 with SignalR | The access listed in [section 8](#8-who-can-access-what). None is for a person |
| Alert rules (optional) | `touchdown-relay-quiet`, `touchdown-relay-refused`, `touchdown-alerts-unsent` | The email about trouble with Touchdown itself. Only with `-TroubleEmail` |
| Action group (optional) | `touchdown-trouble` | Who gets that email |
| Delete lock (optional) | `touchdown-records`, on the container `policy-records` | Nobody can delete the container while it is there. Only with `-RecordsLock` |
| Certificate (optional) | `touchdown-live-<suffix>-<own name>` | The free certificate of an own name. Only with `-CustomDomain` |
| Custom roles | 4, or 6 with SignalR | Rights smaller than Azure's own roles offer, such as "add a record, but not change it" or "save a link, but not read it" |

In Microsoft Entra, not in the resource group:

| Object | Purpose |
|---|---|
| App registration `Touchdown live view` | Sign-in for the pages. Your company only. It has no secret. |
| Its enterprise application | The list of people who can open the pages |
| Two managed identities | How the apps sign in to other services without passwords |
| Graph permission `DeviceManagementManagedDevices.Read.All`, on the relay's identity | Lets the relay look up computers in Intune |
| Graph permission `DeviceManagementServiceConfig.Read.All`, on the relay's identity | Lets the relay read group tags |
| Graph permission `DeviceManagementApps.Read.All`, on the web app's identity. Off by default | Lets the Configurator look up apps in Intune |

App settings both apps get, among others:

| Setting | Value | Why |
|---|---|---|
| `TOUCHDOWN_TIMEZONE` | The time zone you chose | Both apps show and count days the same way |
| `TOUCHDOWN_VERSION` | The version of the last deployment | Shown on the pages. `-Check` compares it with what the relay says it runs, see [Versions](#6-in-azure) |
| `FUNCTIONS_REQUEST_BODY_SIZE_LIMIT` | 1,048,576 bytes (1 MB) | Azure's own limit is about 210 MB. The largest real request is about 300 KB |
| `WEBSITES_CONTAINER_START_TIME_LIMIT` | 600 seconds, for both apps | How long Azure waits for a start before it breaks it off and tries again. Azure's own limit is 230, and 1,800 is the most. On B1 both apps start on one processor: good starts took 14 to 189 seconds, and three of the relay were broken off at 230. It stays under the 12 minutes that the deploy script waits for a new copy |
| `WEBSITE_WARMUP_PATH` | `/warm`, only for the relay | The address Azure asks for during a start, see [Getting ready](#getting-ready) |
| `PSWorkerInProcConcurrencyUpperBound` | 16 for the relay, 8 for Live | How many requests and queue messages run side by side. The rest waits its turn. Azure's own limit is 1,000, and everything then gets slow together |

### 6.5 Encryption

- **On the way:** HTTPS only, TLS 1.2 or newer, on both apps and all three storage accounts.
- **Stored:** Azure's standard encryption with Microsoft's keys. The template does not set up your own keys.
- **Network:** The template does not limit access by network. Access depends on sign-in and roles.

### 6.6 What information is kept

User sign-in name, email address, computer name, serial number, make and model, Windows version, installed programs, app and script results, health readings, policy answers with any reason, and times. It is stored in the `Runs` table, in Log Analytics, in the policy records and in the logs on the computer. Queues hold it briefly, and Teams, Slack or email get part of it.

---

## 7. The pages

| Page | Address | Who |
|---|---|---|
| Live | `/live` | Admins and viewers |
| Metrics | `/metrics` | Admins and viewers |
| Configurator | `/builder` | Admins |
| Digital signage | `/wall` | Admins and viewers |
| Digital signage, all displays | `/wall-tvs` | Admins. The tab opens this for them, and `/wall` for viewers |
| Digital signage on a TV | `/tv` | A TV that an admin gave a code |

**The look.** Every page has rounded surfaces, white or dark, on a soft page color. No surface lies inside another: inside one, thin lines divide. Nothing is see-through or blurred. Text is checked for contrast on the page and on every color (`Dev\design\contrast.mjs`, 4.5 to 1 or more), and high contrast keeps the colors of Windows.

**The colors** mean the same on every page and come from one place, `td.css` and `td.js`:

| Color | Means |
|---|---|
| Green | Done |
| Blue | Running now. Charts that only count are blue too |
| Yellow | Might be an issue, or waits for somebody: late, trying again, needs a restart, no contact, waiting for the policy answer, declined, finished with problems |
| Red | Failed |
| Grey | Not started yet, paused or closed |

The words always say it too, and a screen reader hears "failed", "warning" or "done".

**How a page is made.** Each page is one file that loads nothing from other sites. The look and the behavior they share come from `LiveView\Shared\td.css` and `td.js`. The server pastes both into the page when it sends it, at the marks `/*td-shared-css*/` and `/*td-shared-js*/`. Each mark must be in a page once. The board of digital signage also has `/*td-sign-css*/` and `/*td-sign-js*/`, for `sign.css` and `sign.js`, which draw what a display shows. If a file or a mark is missing, the answer is error 500 and the app log says why, so nobody gets half a page.

**Signing in.** Azure handles Microsoft sign-in before any Touchdown code starts. Two lists decide who gets in, and a person needs both:

1. **Entra.** Only people and groups assigned to the `Touchdown live view` enterprise application can sign in.
2. **The access list**, `access.json`, which admins change in the Configurator, under People. It gives each person or group a role.

| Role | Can |
|---|---|
| `admin` | Everything: all pages, policy records, reasons for declining, the checklist, the alert places, the access list |
| `viewer` | Live, Metrics and Digital signage. No policy records, record numbers or reasons, also not in the log or in instant updates |

- A line for the person themselves wins over their groups. So you can make one member of an admin group a viewer. Without a line of their own, someone in several groups gets the highest role any of them gives.
- A person is matched by object ID. A line with only an address is an invitation. An admin line gives the admin role at the first sign-in within 7 days, and is tied to that person's ID from then on. It only counts once the ID is saved, so it works for one person. The server writes down who added it and when (`addedBy`, `addedUtc`).
- When an admin invitation has run out, the person counts as a viewer, and the Configurator says so. Set the role again to renew it. A line without a date, from before this rule, has run out too, except when it is the only admin on the list.
- Groups are matched by object ID. Entra only tells Touchdown about groups that are assigned directly to the app, and only for their direct members. People in a group inside that group do not count. *Not proven here: this is how Microsoft describes it, and it was not tried in a real tenant.* Assigning groups to an app also needs Entra ID P1.
- The owners of a group decide who is in it, so they also decide who is an admin when that group has the admin role. The Configurator says so next to the group. The log says "admin through group" with the group's ID when such a person changes something or opens a record.
- A new person is added by address only. The server refuses an object ID it has not seen for a person, because it has no right to look it up in Entra. That way a made-up ID can never be the last admin. A group does need its object ID, and a group alone is never enough.
- A sign-in from another tenant is refused, when the app can tell. It reads its own tenant from the token Azure gives it for its storage.
- If someone is in too many groups, Entra leaves the groups out. That person is then not matched through a group, and the log says so. Add them by name.
- Not on the list: refused. No access list yet: nobody gets in, and the page says to run `Set-TouchdownAdmin.ps1` once. If the list cannot be read or is damaged, nobody gets in either.
- The data of Live remembers the list for up to 30 seconds. The Configurator, policy records and `/api/me` read it every time.

The deployment makes the person who runs it the first admin, but only when there is no list. `Azure\Set-TouchdownAdmin.ps1` makes someone an admin when everybody is locked out.

### Live

**Getting data.**

1. `/live` returns the page: `LiveView\Page\index.html`. The server puts a page together and makes it smaller (gzip) once for each process. There is no data in a page, so the browser may use it again for 5 minutes. After that it asks if the page changed, and gets a short "no" (304) when it did not. The Configurator is never kept. A new version of the pages can therefore take 5 minutes to show, or one refresh. Before the rest of the page is there, it already asks for the data, for the role and, when instant updates are on, for their ticket, all at once. Until the data is there, gray lines stand where the rows will be.
   Before this change `/live` was the data. A page that was open during the update still asks there. It gets 401, takes that as a sign-in that ended, and loads itself again.
2. The page asks `/live/data` for data every 3 seconds, or every 30 seconds when its tab is in the background. With [instant updates](Instant-Updates.md) connected, it asks every 10 seconds and changes as soon as news comes in.
3. `/live/data` reads the `Runs` table with the app's own identity, which can read that table but not change it. It returns setups **heard from** in the last 7 days, and the pre-provisioned computers that wait longer than that. The prepared answer stays in memory after it is ready, for 5 times as long as it took to make, with 2.5 seconds at least and 30 at most (`Get-TdSharedList`). So many open pages cost one reading, and making it takes at most about a sixth of the time for each role, as long as it takes 6 seconds or less. While one request makes a new one, the others get the last one at once. They never make it themselves. The last one is only given while its reading began less than 2 minutes ago, so **the list on a page is at most about 2 minutes old**, plus the time until the page asks again. (Only when making it takes more than 90 seconds can it be older: that time plus 30 seconds.) Normally it is the time to make it twice plus the time it is shared. Without a last one that is new enough they wait up to 10 seconds, and then hear "try again" (503, with `waiting`). Live, Metrics, Digital signage and the TV page then say "Getting the list ready. This can take a minute after an update." and keep asking. They show an error after about 90 seconds. The last numbers stay on the page. The log of the open setup is always read fresh. When the answer is made again, the text of a setup that did not change is used again. Admins and viewers each have their own answer. It says how old it is (`ageMs`), so the page never puts it over a newer instant update. Policy records are never kept this way. A browser that can read gzip gets the answer as gzip when it is longer than 4,000 characters, because Azure does not do that by itself.
   **The list stays in memory, and only what changed is read and made again** (`Touchdown.List.ps1`). After a start the relay reads the keys of the 7 days, then the setups that are not finished and the newest 500, and answers. The rest is read in one search and made in pieces of 500, newest first, with each new list. Until then the page says "Older setups are still loading". After that it asks the table only for rows that changed since the last reading, by the table's own `Timestamp` and clock, and 60 seconds further back for writes that were still under way. Every 5 minutes it reads the keys again: removed rows go, and a missed one is found. So a removed setup can stay on the page for about 5 minutes. The pre-provisioned computers that wait longer than 7 days are added to it, and go when they stop waiting. Their list is shared for a minute, so an older copy never takes the place of a newer row. A row that cannot be read is left out of Live and of the totals on Digital signage. Live then says "1 setup could not be read" (`skipped` in the answer), and the log names the setup. **Only one list is filled at a time,** because after an update the small server is busy with everything at once: the second role gets its newest 500, and the rest when the first role has everything. Older setups ("30 days") wait for that too, and Digital signage counts from the list that is there or is being filled. Nobody begins a list again while the one who makes it still shows signs of life, however long that takes. When nobody looked for 6 hours, or the checklist gets or loses its policy, it starts over. Each role and each copy of the app has a list of its own.
>    **The log says how long the search for changes took,** because `Timestamp` has no index and the search goes over everything that is kept: a line when it took over 1 second and was the slowest of its hour so far, and one line an hour with the number of searches and the slowest. Look for `searches for what changed` and `the search for what changed took` in the traces of the web app. What a TV alone causes shows only the slow ones there.
   **The page gets only what changed too.** Each answer has a mark (`rev`). The page says it in its next question (`since`), and the answer is then only the setups that changed (`"delta":true`) and the numbers of those that are `gone`. A page that was away for more than 3 minutes, or asks another copy of the app, gets everything. The mark says nothing about who may see what: the role is checked each time.
4. Log lines are only sent for the setup that is open, up to 600, with `gotUtc` and `raw`. An instant update has the new lines without `raw`, to stay small, so `raw` comes with the next answer of `/live/data`. They are read for each request and not shared. **Download log** gets every line the table still has, in CMTrace format. What the log itself said about a line (`raw`) and when the relay got it (`gotUtc`) are under that line, indented, with the times in UTC. A very long log loses its oldest lines. The page and the file both say how many.
5. For an admin, a setup with a policy answer has a link to its record, which opens at `/record/<number>`. The page asks `/api/me` for the role once. An admin also gets the Configurator in the header. The browser tab keeps the last known role (`td.role` in `sessionStorage`, only the word `admin` or `viewer`), so the next page shows the right links from the start. `/api/me` still decides and corrects it. On the first page of a tab the link keeps its room but cannot be seen or used until the answer is there. "No longer on the list", "sign-in has ended" and **Sign out** clear the role. If `/api/me` does not answer and no role is known, the Configurator stays hidden and records still show a link. The server refuses what is not allowed.
6. Instant updates go to every open page, so they never contain a record number or what a person wrote about declining. The page keeps the ones it already has for the same answer, and an admin's page asks `/live/data` for the rest.
7. `/live/older` gives the setups last heard from 7 to 30 days ago, without logs. It has the same shape and the same rules for each role as `/live/data`. The page asks for it only when someone picks 30 days, and again every 5 minutes. The answer is shared for 60 seconds, one for each role.
8. `/live/data?log=<setup ID>` also works for a setup in that older list. It is then added to the answer, with its log. A number that is not in either list adds nothing.
9. The server decides for each setup: `status`, `needsAttention`, `preProvisioned`, `stage`, `stagePercent`, `startedAt` and `endedAt` on the relay's clock, and `replacedBy`. Metrics and the alert "No contact" use the same functions. After a failed pre-provisioning, `stage` is the step Windows named and `stagePercent` goes no further, also when the apps went on installing: Apps when the apps are the only step in the reason, otherwise Device setup. A new try or a success clears that. `state` is still what the computer said last. `now` says what is going on: which apps install, download or wait, what failed and why, the network, and how many scripts worked. It is made when a report is saved.
10. The page has a small copy of these rules, in one block between `<older>` and `</older>`. It is only used for the few minutes when the relay and the pages are updated one after the other. A test proves that both give the same answers.
11. The page draws at most 4 times a second, however many instant updates come in.
12. When the sign-in ends, the page loads itself again once, and Microsoft signs the person in again. If that does not work it says "Your sign-in has ended. Refresh the page." Someone who is taken off the access list sees nothing more: the page closes its connection, clears the screen and stops asking.

**What it shows.** One row for each computer: status, computer, person, site, setup, apps, duration and when it started. Under the setup bar is what it is doing, or what went wrong. Every row is the same height, and long text ends in dots. A narrow window leaves out columns: Started below 1240 pixels, Site below 1101, Apps and Duration below 1001. `COLS()` in the page decides that in one place. What is left out is in the open row, some of it under **More details**. On a phone, a row shows the person under the computer name instead of the model.

Click a row to open it. From top to bottom it shows:

1. **The stages** under a bar with one part for each, or as a list on a phone. A finished stage is green, the one that runs blue, also while it waits for the policy or the window was closed, and yellow when the setup is late or has no contact. A failed one is red. The next ones stay grey. Each stage that began has the time it started, and the one that runs also how far it is: "6 of 12, since 9:58 AM". The relay sends these times as `stageTimes`, only for the computer that is open and only when it knows them (`Get-TdStageTime`, from the same times as Metrics). An unknown time stays empty. An instant update does not have them, so a new stage gets its time with the next answer of `/live/data`, at most 10 seconds later.
2. **What is going on:** what went wrong and why in red, then one sentence. It also says when the computer was pre-provisioned or resealed, "worked out by Touchdown" when Windows did not say it itself, how long it was switched off, and the answer to the policy with the link to its record.
3. **More details**, closed at first, with the computer in small grey text: person, serial number, model, Windows, group tag, site, the approximate location, memory, free disk space, version of Touchdown, restarts and the time it took. Under it the network, processor, memory in use and busiest program, when they are known.
4. **Apps and scripts** at the left: name, state, and the time it took, the percent, or which try it is. What is done is green, what runs is blue, what is late, tried again or needs a restart is yellow, and what failed is red. What only waits for its turn is grey. An app that failed once and then installed is green here, and its old line in the log stays red. A health script that found something is yellow. An app that the log has not named yet comes from the checklist. The version and size of an app show when the mouse is on it. The first 12 are there, and a button shows the rest. What failed is always there. The number in the heading counts the required apps, the same as in the row.
5. **The live log** at the right, newest first: time, source and text, and **Download log**. Every line is there, nothing is filtered. Like in CMTrace, the whole line has a light color when it says how something went: [see below](#colors-in-the-log). The source is Windows, Intune, Touchdown or Person, and only when the line itself makes that certain (`whence` in the page). Otherwise it is empty.

One row is open at a time, and a thin line down the left holds it together. Log lines that are on the page already are not made again at an update. A line with `raw`, `gotUtc` or a source has **Details**, which opens under it: when it was written and received, the log name, the event number, the level, the record number, the source and the original text, with **Copy**. It is always shown as text, never as HTML, and it stays open when new lines come in.

#### Colors in the log

| Color | Lines | Type in the downloaded log |
|---|---|---|
| Red | Something failed: an app, a script, an update, a stage, the setup | 3 |
| Yellow | Might be an issue: late, tried again, needs a restart, a health script found something, low disk space, no network, a declined policy | 2 |
| Green | Something finished or worked | 1 |
| None | Everything else: started, downloads, health, notes | 1 |

The page never guesses (`lineKind` and `logText` in the page):

- First what the line itself says counts, in the words Touchdown writes. A name in the line, such as an app called "FAILED tool", does not count.
- "This can also come in a setup that goes well" always means no color.
- Only when the words do not say how it went, Windows' own level counts: Critical, Error and Warning are yellow. Never red, because Windows also writes errors in a setup that goes well. Then the line also says "Windows calls this: warning". Lines from Intune's log files have no such level.
- When neither is clear, there is no color.

In the downloaded log each line of the details is an entry of its own with type 1, so an old word like "error" in it does not turn it red. Microsoft describes that CMTrace takes the color from the type in this format. *Not tried here in CMTrace itself.*

**Tabs.** In progress, Pre-provisioned, Needs attention and Finished, each with a count. Pre-provisioned holds the computers that Windows calls done (or, without its word, that have all their apps) while nobody signed in to them yet, so they can be handed out. Under the bar it says "Press Reseal", and after that "Resealed at 6:14 PM: waiting to be handed out". A computer leaves it when somebody signs in, and not when it is only switched on again ("Setup resumed"). One where Intune already installs the apps for the person never gets there. The relay decides this in one place, the status `ready` from `Get-TdRunStatus`. Row, counter, tab, bar and sentence all go by that status, on Live, in Metrics and on Digital signage. With a relay from before `preProvisioned`, the page goes by the name and email alone. **It does not go back only 7 days.** A computer in its box sends nothing, maybe for weeks. It never says No contact for that, and it stays under this tab for up to a year, until somebody signs in or it is set up again. Switched on again, it is No contact after 60 minutes of silence. `Get-TdWaitingRow` reads these apart, once a minute at most, for Live and Digital signage. The other tabs go back 7 days, or 30 when that is picked. A computer moves from tab to tab by itself. Searching looks in all of them, and the counts show where the match is. Finished shows the newest 25 until someone picks **Show all**. A link from an alert opens the tab that computer is in, with its details open.

**Motion.** Only two things move: a row that opens or closes, and the length of a bar. A computer that is still there is never made again, so nothing blinks or jumps when new data comes in. When somebody has scrolled into the list, the row they look at stays where it is. All of it is off for people who asked their computer for less motion.

**Duration.** From the start of the setup until now, or until it was finished. For a pre-provisioned computer that waits for its person, the clock stops when pre-provisioning is done. The time it was switched off in its box (`AwayMinutes`) is left out here, in Metrics, on Digital signage, in alerts and in the daily summary.

**Period.** The numbers at the top are for the last 1, 7 or 30 days. A computer that is still being set up is always shown. "Typical duration" is the middle value of all finished setups, so one very slow computer does not change it much. Metrics uses the same.

**Stages.** The bar goes through Started, Device setup, Apps, Account setup, Desktop, Checklist, Policy and Finished. Only the stages your company uses are shown. There is no Policy stage when the checklist has no policy, and Account setup says Skipped only once the desktop is there, because only then is it certain. When a required app failed, Apps is red, also when the computer is already at the desktop. The bar never goes back while the page is open, except after a red screen or when a computer is pre-provisioned once more. Only a finished computer reaches 100%.

**Sharing.** **Copy link** copies the view: `live?tab=help&site=Austin`, or `live?run=<setup ID>` for an open computer. **Export list** saves the computers on the tab as a CSV file.

**Site.** The page can show and filter by [site](#site-and-imaged-at) when at least one computer has one. An opened computer shows "Imaged at", with "(approximate)" behind the place.

**Is the page itself working?** The foot of the page says when it was last updated, and whether instant updates are on or it checks every 3 seconds. While they are being connected it says "connecting...". When the connection is lost for more than one try, a note says so with the time of the last update, and the computers turn pale. One note at the top says what is wrong with Touchdown itself: refused reports and why, a certificate that ends within 60 days, alerts that were dropped or could not be sent, history that could not be saved, no check for 45 minutes, and no report from any computer for 3 days.

**Set up again.** When a computer was set up again, for example after it was wiped, the older setup says Replaced. It is under no tab and in no count. A search finds it under Finished. The page goes by the Intune device or the serial number, never by the name alone. Two people who share one computer both stay, unless it was set up from the start in between.

The table keeps up to 1,000 lines each for device setup and the desktop, and fewer if the lines are long. Health readings and download progress go first. Log Analytics has the full history.

**What the statuses mean**

A row shows one of five words with a dot, and the exact reason under it: In progress, Pre-provisioned (a ring), Finished, Needs attention and Failed. The table has the exact statuses behind them.

| Status | Meaning | Tab |
|---|---|---|
| In progress | Setup is going on. The card shows the stage it is in | In progress |
| Pre-provisioned | All apps are there and nobody has signed in yet. It stays here in its box, also after weeks without news, and when it is switched on again, until somebody signs in | Pre-provisioned |
| Window closed | The person closed the window before the end. It comes back at the next sign-in | In progress |
| Running late | Past `overdueMinutes`, 120 by default, or a step is past its own time limit. When it then goes silent it says No contact | Needs attention |
| No contact | No news for more than 10 minutes, or for a day after someone closed the window. The alert waits longer: 30 minutes. A computer with all its apps gets 60 minutes, for the alert too, once somebody signed in or it was switched on again, because people switch it off before they sign in. At the sign-in page it still sends, so it is not in here. Nor is a computer that said it stops sending on purpose (`quiet-on-purpose`, until something new comes) and has its apps. Without an app it needs it is in here, with "Stopped reporting on purpose", and no alert goes out | Needs attention |
| Policy declined | The person declined. It stays here until they accept | Needs attention |
| Setup failed, or Pre-provisioning failed | Windows said that pre-provisioning failed, or Touchdown gave up after `giveUpHours` with the computer on, 48 by default, or after 14 days | Needs attention |
| Finished with problems | It finished, and something is still wrong. The relay sends `problems` with it. When it is solved, it moves to Finished by itself | Needs attention |
| Ready to work | Every required item is done, and the policy is accepted. Without a policy: the window was closed at the end | Finished |
| Replaced | An older setup of a computer that was set up again | None |

### Metrics

`/metrics` shows numbers over the last 1, 7 or 30 days. It starts at 7 days and remembers the choice. The boxes at the top are Finished, Typical duration, Without problems and Longest stage. Below them are the top problems, setups per day, time in each stage, slow apps, sites, network in use, policy answers, models and weekdays. Admins and viewers see the same.

The page asks `/metrics/data` for the period that is picked. The first time it asks right away, before the rest of the page is there, for the period picked last time in this browser. The answer is one short line for each setup, without a person, a computer, a serial number or an ID. The page adds the lines up, so it can pick a site without asking again.

**No visit waits for the numbers.** Making them takes seconds, so a visit gets the last ones at once, with their age (`ageMs`, by the clock of the server). The page shows the time of the numbers, such as "Updated 12:42 PM", and not the time of the answer.

- When they are older than a minute, the page asks again with `new=1`. Only that question makes new ones. The page keeps what it shows until they are here, and then changes in place. Nothing is made while nobody looks.
- All three periods are made together from one read of the table, so another period is ready too. All PowerShell workers of the app share them (`Get-TdStore`), and only one makes them at a time. Another copy of the app has its own.
- What was worked out of a setup is kept, and done again only when its row changed. For an hour after its last report (a day when it is paused) time alone can change it, so until then it is done every time.
- After a start there are no last numbers. So Live, the Configurator and the page for TVs ask for `ready=1` a few seconds after they open. The server then makes them when the last ones are older than 10 minutes, and not while the list of Live is still being filled. Somebody who opens Metrics before that waits for the first ones, and gets the picked period alone (`part`), because that is less work. The page then has the others made.
- Numbers older than 72 hours are not given any more. The next visit then waits for new ones.

With 1 or 7 days the answer also has `before`: the totals of the same number of days just before, to compare with. It is left out when nothing was set up then. For 30 days there is none, because finished setups are only kept 30 days. That is also why 90 days is not offered.

**What counts**

- **Finished** means that every required app and sign-in is done. The day is the day that happened, in the time zone from `TOUCHDOWN_TIMEZONE`.
- **Typical duration** is the middle value, from the start of the setup to the moment every required item was done. The average stands next to it.
- **A problem** is one of these: an app did not install, an item was late at any time, the setup ran late or failed, there was no contact with the computer, the policy was declined or never answered, or account setup was still going on at the end.
- A setup in progress is not counted yet. One that has all its apps and waits for its person is not counted either, because it may still be in its box. When somebody signed in or it was switched on again, and it is silent for 60 minutes, it counts as No contact.
- When a computer was set up again, only the newest setup counts. The rule is the same as on Live.
- **Network in use** comes from the health line that a computer writes during setup, every 30 seconds at first and less often after about 2 hours. It is the traffic at that moment. The relay keeps the highest download and upload of each setup, and the page shows the average of those for each site, and the lowest. It is what setup used and not a speed test, so the connection itself can be faster. Setups from before this was kept have none.

**The stages**

| Stage | From | To |
|---|---|---|
| Device setup | Touchdown lands on the computer | The first app starts |
| Apps | The first app starts to download or install | Windows says device setup is finished |
| Account setup | Windows starts the account part | Windows says it is finished. Missing when a company skips that part |
| Desktop | The setup screens are finished | The checklist opens for the person |
| Checklist | The checklist opens | Every required item is done |
| Policy | Every required item is done | The first answer to the policy |

An app's install time includes its download and every try.

**Clocks.** A new computer's clock can be hours off. Each report says what time the computer thought it was, so the relay takes the difference off before it keeps a time. A time is left out when it is negative, longer than 12 hours, or longer than the relay has known the computer plus one hour. Every average says how many computers it rests on.

Setups from before this was kept still count. They have a total time, and sometimes the last two stages, but no other stages and no app times. When no computer has a site, everything about sites is hidden.

### Digital signage

**The tab opens two things.** For an admin it is the page with all displays (`/wall-tvs`), and **Open full screen** there opens the board. For a viewer it is the board itself (`/wall`). `/wall` stays the board for everybody, so a screen on the wall that is signed in as an admin keeps showing it.

`/wall` is made for a screen on the wall. It reads only `/wall-data`, every 15 seconds, and does not use instant updates.

- **Four counters:** In progress, Pre-provisioned, Needs attention (with the failed ones) and Finished today. By the same rules as the tabs on Live.
- **One sentence** is in the answer, and the page does not show it any more. It is there when at least 3 computers have the same trouble in the last 2 hours, for example "6 computers failed pre-provisioning in the last 2 hours, 5 of them at Austin." In this order, and only the first one: failed at the same step, no contact, late at the same step. Pre-provisioning is one step. Only the newest setup of each computer counts. It goes away when fewer than 3 are left. The rule is `Get-TdWallPattern`.
  **Only what has a real time counts.** A failed setup has one: the red screen, or its end. No contact is the last report. Late is when the first item on the checklist became late. A setup that is only overdue has no time of its own, so it is on the list but not in the sentence. The same for a failed setup from before the end was kept.
- **A line for each computer** that is not finished, or finished today: its name, or the serial number while it has none, one of the five words with a dot, a bar with its percentage only while it is In progress, and how long it took. The number is the same as the bar, and at most 99% until the setup is finished. Pre-provisioned has no time. It never says why or where: that is on Live. One that finished with problems is Needs attention until it is solved, like on Live. What needs somebody comes first and stays on every page, up to half of the room. The rest turns a page every 20 seconds, 8 pages or as many as the open ones need. Up to 8 computers share the whole room, so the lines get larger. Up to 4, the bar has a line of its own. One wide list when all of them fit, otherwise two beside each other. Against burn-in, the page moves by up to 3 pixels of a Full HD screen each minute. An answer has 500 lines at most. The words and colors come from `td.js`, like on Live.
- **When no new data comes in,** the line at the bottom says "No new data since 10:12 AM". After an hour the whole screen says it. When all is well there is nothing.
- **Names of people** are not there. On `/wall` somebody can turn them on with a button. They are off again when the page opens, and the button never changes a TV.
- **It costs almost nothing.** The list Live keeps in memory holds what the wall needs next to each setup (`ConvertTo-TdWallFact`), so a screen reads nothing from storage by itself. The answer is shared for 30 seconds by all screens with the same choice. With 500 setups it takes about 40 ms to make on a PC, and 3 KB to send. A setup that was removed can stay for about 5 minutes. After a start there is no answer until the whole list is there, because counters of a part would be wrong.
- **Sites** are named by their group tag, and only when at least 3 of the counted computers have that tag: those of the last 7 days, and pre-provisioned ones that wait longer. All others have no site here. Neither does a tag with an @ or a comma in it. **One site is the exception:** `/wall?site=` and a TV for one site always show that site, also when it has one or two computers, because somebody asked for it.
- **`/wall?site=Austin`** shows one site. **`/wall?theme=light`** or **`dark`** is always that look. Without it, the setting of the screen counts. Escape or a click on the word Touchdown goes to Live. The buttons only show when the mouse moves or a key is pressed.
- **`/wall` needs the same sign-in as the other pages.** The page loads itself again after 4 AM. When the sign-in ends, the screen says "Sign in again to keep this display going". The sign-in session in Entra decides how long that takes.

**On a TV, without a Microsoft sign-in.** This is off until somebody turns it on, in Setup (also later, with an update) or with `-WallTv`, because it opens three addresses for everybody. An admin opens Digital signage and chooses **Add a display** (`/wall-tvs`). *Display* is the word on the page for a TV that has access. They give it a name, choose what it shows and how long it keeps access, if they want for one site, and get the address `/tv` and a code of 8 digits to send to somebody. That person opens the address on the TV and types the code.

- A code works once, for 24 hours or for 1 hour. The admin chooses, and 24 is the default. At most 5 wait at the same time. It is shown once: Touchdown keeps only a keyed fingerprint of it. A code that waits can be cancelled.
- **What it shows:** a template, a playlist, or the same as a group of displays. See the next part.
- **Computers:** serial numbers, computer names, or none. Serial numbers is chosen at first. So are the names of sites. With computer names, a name with an @ is replaced by the serial number, and so is one with the user name of that setup in it, or a part of it: `SMITH-LT` for `pat.smith@contoso.example`, with or without accents. Touchdown cannot see that a nickname or initials are a person, and it has nothing to compare while no user is known. So computer names are only for companies whose computer names never say who uses them.
- **A TV for one site** shows only the computers with that group tag, and always shows that site and each of its computers, also when there is only one. Only a group tag that a computer of the last 7 days has is taken.
- **Names of people** are off for every TV, also for each one from before this choice. An admin turns them on for one TV with **Names of people** on the page of that display, and the page then says: "Everybody who can see this screen can read who gets which computer." The server decides (`people` on the entry of the TV, `Invoke-TdTvPeople`). Off, the names are not in the answer of `/tv-data`. On, each line of a computer has the field `person` when somebody signed in there: only the user name, without the part after the @ and without a domain. Turning it off works within about 20 seconds, when the TV asks again, also when another server saved it: for a TV with names, the list of TVs is never older than 2 seconds. If that list cannot be read, the TV goes on without names. The page itself takes the names away when there was no answer for 3 minutes. A TV without computers, or with the totals from before, has no place for a name.
- **An answer to the policy** is never on a TV. Until the setup is finished, the server works it out as if nobody had answered yet (`Plain` in `ConvertTo-TdWallFact`), so the line, the counters, the order and the sentence are the same with and without an answer, also when the computer goes silent.
- **How long it keeps access:** 1, 7, 30, 90 or 365 days from the moment it is added. 30 is chosen at first. The server looks at it with every request. Near the end, the last tenth of the time and at most 3 days, the TV says it and the page marks it. **Extend** gives it a new time from now, which can also be shorter. Nobody has to go to the TV. A TV that was off for 90 days needs a new code too.
- The TV has a cookie of its own and gets its answer from `/tv-data`, also after it was switched off.
- **A TV from before this choice** keeps what it had: only the totals, its own setting for the names of sites, and one year. An update never shows more on a TV. Near the end of its access, it says that too. To see computers there, choose what it shows on the page of that display. The TV needs no new code.
- **Before you go back to version 1.3.1 or older,** remove the TVs or use `-WallTv:$false`. The older one does not know the end date, and would give each TV a year from the day it was added.
- The page shows each display with its name, site, when its access ends, and whether it is there. When a TV was last seen is written down every 5 minutes. **Online** is up to 8 minutes ago, **Late** up to 15, and then it is **Offline** (`Get-TdTvAlive`). The picture on a display is made from the answer that TV gets now (`/api/wall-tvs?preview=1`, every 30 seconds), and drawn by the same `sign.js` and made small. It is not a photo of the TV, and names of people are never in it. Each different answer is sent once, and all of them come from the list in memory, so 50 displays read no setups. When there was no answer for 3 minutes, a plain drawing takes its place. Click one for what it shows, who gave it access, **Extend** and **Revoke**. Revoking works within about 45 seconds. The TV then goes back to the code.
- The name, the site, the computers, the colors and what a display shows can be changed on its page, without a new code. The TV has it within a minute. Each change says which version of the display it is about (`rev`), so when two admins change the same one, the second is told to look again and nothing is lost.
- While TVs are switched off, the page says so, what turning it on opens, and how to do that. The page itself cannot turn it on.
- 5 tries an hour for one internet address, and 20 an hour for everybody together. After that no code is taken until the next hour. TVs that were added keep working. When the 20 are used up, the places that get "Setup failed" get one alert, "Too many wrong TV codes", at most once a day.
- At most 50 TVs and codes together.
- `-WallTv:$false` turns all of it off. Admins can then still see and remove the TVs.
- A problem with storage never throws a TV out: it keeps its cookie and tries again. The code is in `Touchdown.Tv.ps1`. Why it is safe to open: [security architecture](SECURITY-ARCHITECTURE.md#digital-signage-on-a-tv).

**What a display shows** (`Touchdown.Signage.ps1`, the **Library** on the page of an admin):

| Word | What it is |
|---|---|
| Widget | One thing on a screen: the four counters, the list of computers, *Can be handed out* (pre-provisioned), *Needs attention*. There are 25, listed below |
| Template | A ready-made screen with a layout and widgets. It is in the code, and nobody can change or delete it. **List** is the board of `/wall`, **Big numbers** has the counters only, **Site at a glance** has what can be handed out and what needs attention, **The week** has numbers of the last 7 days and never a computer. With fewer than 3 computers it gives no typical time and no share without problems |
| Screen | Made by an admin from a template, from another screen or from nothing: a layout (one, two or four areas, or a band with one area below it), a widget in each area with a few settings, and a message at the bottom if they want one |
| Playlist | Up to 10 templates and screens in an order, each for 10 seconds to 10 minutes. Never another playlist |
| Group | Displays that all show the same. What they show is changed in one place |

- **How it looks and what it may say are apart.** The site, the names of computers and the names of people stand on the display and are set for each one. So a change in a playlist or a group can never make a TV show more than was allowed for that TV.
- **Draft and Publish.** A change of a screen or a playlist is saved as a draft, and no display has it until somebody chooses **Publish**, which says how many displays it reaches. A group changes at once. So does everything that takes something away: revoking a TV, or turning names of people off.
- **Nothing that is in use can be deleted** without choosing what takes its place. When something is missing anyway, or is not known to this version, the display shows the four counters: never nothing, and never more.
- **When a change arrives.** Each server keeps the lists for up to 30 seconds, and a TV asks every 15. So after a change, a Publish or a delete, a display can show what was there before for up to a minute, and two displays can differ that long. Names of people are the exception: there no server goes by a list older than 2 seconds.
- **When the library is damaged** the page says so, and displays can still be changed and revoked there. Displays with a screen of their own, a playlist or a group show the four counters. Nothing is saved over the damaged file. Bring back or delete `library.json`.
- **The answer of `/tv-data`** for the list or the counters is the same as before. For anything else it has `screens` (layouts, and for how many seconds), `sets` (the data, once for each different widget) and the four counters. A widget gets only its own data: a display with only *Can be handed out* gets no other computer. `sign.js` draws it. A layout or a widget that the page does not know becomes the counters.
- **Taking turns** is done by the page. A list that does not fit goes on to its next page every 20 seconds, and each time its screen comes back.
- It is kept in `library.json` in the container `touchdown-tv`, next to the list of TVs: at most 30 screens, 20 playlists, 20 groups and 200 KB. Each server reads it at most every 30 seconds, and only when a TV needs it. An older version does not know this file and leaves it alone. It shows the list where that was chosen directly, and the counters for everything else.
- **The widgets** are in one list, `$script:SignWidgets`, and the page gets it from there. Each one says which areas it fits and which settings it has: a site, a period (1, 7 or 30 days) and how many rows.

| Made from | Widgets |
|---|---|
| The list Live keeps in memory | Four counters, Computer list, In progress, Can be handed out, Needs attention, Where setups are now, Installing now, The same trouble, The last 7 days, Finished per day, Typical time, Without problems, Setup scripts, Checklist, Sites, Windows versions, Pre-provisioning |
| The numbers Metrics keeps | Time for each step, Apps that failed most, Apps that take longest, Most common problems, Policy answers, Time by model, Network speed during setup, and Typical time and Without problems of 30 days |
| The screen itself | Message: plain text, 200 characters at most |

- **Numbers of Metrics on a display.** A display never waits for them. When they are older than half an hour, the answer says `more`, and the page asks `/tv-data?ready=1` once. The server makes new ones only for a display that shows some, and never more often than every half hour. Until there are any, the widget says that they are on their way. Without such a widget nothing is made.
- **Fewer than 3 computers:** no average, no typical time, no share, no site, no model, no Windows version and no item of the checklist. An app that failed or is being installed, and a problem, are counted from 1, without a computer.
- **Left out on the server, not only on the page:** the name of a site on a display that may not name sites, also inside the sentence of *The same trouble*. The time people took to answer the policy. And every name with `@`, `<`, `>` or `\`, because that can be a person, an account or HTML.

### Configurator

`/builder` is where an admin changes Touchdown. The file is `LiveView\Builder\index.html`.

**The first time** it asks six things, one after another: Company, Apps, Sign-ins, Policy, Alerts, Publish. Those steps open by themselves only when nothing was ever published: `first` is true and `versions` is empty. Otherwise the page opens with everything in one list. The steps always start from the checklist the server sends, so settings that are there already stay. Only a company name that nobody filled in yet is guessed, from the address of the admin, and it can be changed. Anyone can go through the steps again later.

| Part | Address | What an admin can change |
|---|---|---|
| Everything | `/builder#all` | The list of all parts. Each one opens in place |
| Company | `#look` | Logo, logo for dark mode, taskbar icon, company name, color, light or dark, and the see-through window |
| Words and help | `#words` | The headings, the help line, the help desk link, and every small word in the window |
| Apps | `#apps` | What installs on its own: the order (drag, arrow keys, or Move up and Move down), names, help texts, required or optional, and time limits. Add apps [from Intune](#apps-from-intune), or type the exact name of one. Switch one off |
| Sign-ins | `#signins` | The same for what people do themselves, with the words on the button and the OneDrive backup check. Both are in one list in the checklist. What has a button is a sign-in |
| Policy | `#policy` | On or off, a link or written text, and the rules for accepting and declining. A text file is read in the browser and put in the box. PDF and Word files are not taken |
| Timing | `#timing` | When the window opens, who sees it, how often it checks, and when a setup takes too long |
| Alerts | `#alerts` | Which alert place gets which alerts, what they show, and a test. Teams and Slack places can be added. Email places can be changed, not added |
| People | `#people` | Who is an admin and who is a viewer |
| History | `#history` | Go back to an earlier version of the checklist |
| Review and publish | `#review` | The list of changes, and what to fix first |

#### Apps from Intune

**Add another app** shows the Windows apps in your Intune, when that is turned on. An admin searches, picks some, sees what Touchdown will look for, and adds them. Nothing is published by that. Typing an app in yourself always works.

It is off until somebody turns it on in Setup or with `-AppSearch`. The identity of the web app then gets one right, `DeviceManagementApps.Read.All`. [What else that right opens](SECURITY-ARCHITECTURE.md#looking-up-apps-in-intune).

The page asks `POST /api/builder/apps` (`Touchdown.Apps.ps1`). Like every change in the Configurator, it is only for admins and only from Touchdown's own page. It is a POST for that second check, and it changes nothing.

| The page sends | It gets |
|---|---|
| `{}`, or `{"again":true}` for a new list | Name, publisher, type, and assigned or not, for each Windows app |
| `{"id":"<app>"}` | The check for that app, and if Intune requires it for someone |
| `{"icons":["<app>", ...]}`, 10 at most | The pictures. Only PNG and JPEG, up to 200 KB and 2,048 pixels on a side |

**What is filled in.** Touchdown never guesses a check. It uses what Intune itself looks for:

| In Intune | In Touchdown |
|---|---|
| One rule for a file, a product code or a registry value | The same check, with the version when Intune asks for that version or newer |
| A registry value that looks like a license key | The same check, and the page shows the value. The admin has to say that is fine, because every new computer gets it |
| A registry value longer than 200 characters | The admin types the name |
| Exactly one version | That version or newer. The admin has to say that is fine |
| More than one rule | Touchdown can check one thing, so the admin chooses which |
| A script, or a rule Touchdown has no check for, such as a date | The admin types the name |
| A line-of-business app | The product code of an MSI, or the package name |
| A Microsoft Store app | Intune does not say how to find it, so the admin types the name |
| Microsoft 365 Apps and Edge | Touchdown's own check. The admin has to say that is fine |

A check in the registry or in a folder that SYSTEM cannot see turns green after the person signs in, and the page says so. An app counts as required when it is assigned as required to anyone. **Setup waits for this** then starts as on.

**Limits.** 2,000 apps and 20 pages, 8 MB for an answer, 40 seconds for the list and 15 for one app. All admins share the list for 5 minutes. Only one request at a time gets it from Intune, and the others wait 10 seconds at most. When Intune asks to wait, Touchdown does not ask again before that time.

| The page says | Why |
|---|---|
| Touchdown may not read your apps yet | The right is not there, or Azure has not passed it on. That can take some hours |
| Intune is busy | Intune asked to wait, and the page says how long |
| The list of apps is not ready yet | Somebody else asked for it just before, and it takes longer than 10 seconds |
| Intune did not answer | No answer, or not in time |
| No app matches | Nothing with these words. Apps for phones and Macs and web links are left out |

**Publishing.**

1. The page sends the whole checklist, and the ETag (a mark for that exact version) of the one it started from.
2. The app checks the role, that the request came from its own page, and the size (300 KB at most).
3. The relay address and the version are taken from the checklist that is online, never from the page.
4. The checklist is checked with the code computers use, and compared with `builtin.json`. A picture must also start with the first 8 bytes of a PNG (`Get-TdPictureProblem`, which Setup and `Set-TouchdownChecklist.ps1` use too). Any problem comes back in plain words, and nothing is saved. When the policy is taken out, the page asks once more before it sends anything.
5. The checklist online now is copied to `history/`. If that fails, it stops.
6. The new one replaces it, but only if nobody else changed it in between. Its metadata holds the object ID of the person.
7. One line goes to the function log: `AUDIT <time> <object ID> publish done`.

Computers get it the next time they ask, within about 15 minutes.

**Before a checklist is online,** `/api/builder` answers with `first: true` and the built-in checklist, or `touchdown.starter.json` when there is none. `canPublish` is false without the built-in one, and `message` says what to do. The page then starts from that one and says that nothing is online yet.

Good to know:

- **The preview** next to the settings shows the window with made-up details. Click a part to go to its setting. It is a drawing, not the real window, so small things can look different.
- **What the page does not show stays as it was.** It changes the checklist it was given. The wording of alerts, start tasks, Intune names, what a button opens and settings it does not know are sent back untouched. The one exception: the link behind a button that opens a single web page can be changed.
- **Pictures** are made smaller in the browser and saved as PNG inside the checklist: a logo at most 360 by 64, the icon 64 by 64, each at most 40,000 characters. SVG files are not accepted.
- **A settings file.** Download JSON saves the checklist as it is on the page, without alert links or people. Import reads a file or pasted text in the browser, refuses anything that is not a whole checklist, and shows what would change. The relay address and the version stay the ones that are online, and `linkSites` is left out. It is then a change like any other: nothing is sent until an admin publishes, and the server checks it like everything else.
- **Changes that are not published** are kept in that browser, one copy for each open tab. A tab never changes the copy of another open tab. What a closed tab left is offered the next time, for 60 days. It is only the checklist: never the list of people, an alert place or a link. The browser also asks before the page closes with something unsaved.
- **Alerts and People are saved right away.** They are not part of publishing.
- **The link of an alert place** is only in its own hidden box and in the one request that saves it. The box is emptied after saving, canceling, going to another part, or when someone else saved first. A saved link is never shown again. It can only be replaced. The box shows dots but is not a password box, so browsers do not offer to keep the link.
- **The example alert** is made from made-up data the server sends. The page draws it with the same text in the same order as the relay sends to Teams, Slack or email. A test compares the two.
- **Two admins at once.** If someone else published first, nothing is sent. The page gets their version, puts this admin's changes on top, and asks to check and publish again. Alert places and people work the same way. In a list, such as the alerts of one place, the addresses or the order of the apps, what each of them added, removed or moved stays. It can show what the other person changed.
- **Going back.** An earlier version from History is loaded first. Computers get it after it is published.
- **New settings and older computers.** A Touchdown that does not know a setting refuses the whole checklist and keeps its last good one. `brand.glass` is only written when it is `false`, so a checklist with the see-through window on still works for older computers.
- **Each part loads on its own.** The checklist, the alerts and the people have calls of their own. When one fails, only its part says so.
- **A call takes a minute at most.** After that the page says it may have been saved already. Trying again looks first, so nothing is published or added twice.
- **Two policy rules need the package.** "They have to answer" and "Sign them out if they decline" can only be switched on when the built-in checklist has them on. The page shows the reason next to the switch.
- **Invitations.** An admin added by address shows "Invited, waiting for the first sign-in". After 7 days the line says that the invitation ran out. Setting the role again and saving starts a new one.

The page cannot add a mailbox for alerts, or change the words of the alerts, the policy document or anything in Intune.

---

## 8. Who can access what

| Who | Can | Cannot |
|---|---|---|
| Person on the computer | See the window, add notes to `Drop`, read the checklist and the app problems | List `Drop`, open `Private` or the logs, use the certificate |
| Administrator on the computer | Everything on that computer, including faking reports from it | Report as another computer |
| The sender (SYSTEM) | Everything on that computer. Get the online checklist from the relay. | Read anything else from Azure |
| Relay identity | Blobs, queues and tables in its own storage account; read the online checklist, the access list and the alert places; add and read policy records; read secrets; send to Log Analytics; read Intune devices; send email from the one alert mailbox, if you set that up | Change or delete policy records, change the checklist or who is an admin, change anything in Intune, send from any other mailbox |
| Web app identity | Read the table `Runs`; read policy records; read, add and change files in `touchdown-config` and `touchdown-access`; save secrets in Key Vault; add messages to the queue `touchdown-test`; everything in its own storage account, which it needs to run; read the apps in Intune, only when that is turned on | Anything else in the relay's storage; read, list or delete secrets; delete files in the records account; anything else in Intune; change tables or records |
| A TV that was added | See what an admin chose for it: computers by name or serial number, or counters, of all sites or of one | See a person, an email address, a policy answer, a log or a location. Anything else |
| Viewers | Open Live, Metrics and Digital signage, export lists and logs | Open policy records, see reasons, open the Configurator, change anything |
| Admins | The same, add, extend and remove TVs, open policy records, change the online checklist, the access list and where alerts go, and send a test | Change the relay address, add a program or task the built-in checklist does not have, change records, see a saved link, add a mailbox |
| The person who ran Setup | Open the pages, as the first admin. Rights on files and secrets only while a script runs | Read files or secrets without giving themselves a role first. An Owner can do that, and it shows in the activity log of Azure |
| Others with rights in the subscription | Whatever their Azure role allows, including the history | |
| Members of the Teams or Slack channel, or people who get the emails | See the alerts | |

Access to Log Analytics is not set by the template. It follows your normal Azure roles.

---

## 9. What happens when a part fails

| What fails | What happens | What is lost |
|---|---|---|
| **On the computer** | | |
| The platform script or installer | It reports an error and a code other than 0. Intune decides whether to try again. | No Touchdown until it works |
| One check | That item stays open and is checked again | Nothing |
| A question to Windows never gets an answer | The check or the part is left behind, and the rest goes on. See [the sender](#47-the-sender) | That item stays open |
| The window crashes | `error.txt` is written. It returns at the next sign-in with progress kept. | Nothing |
| The sender crashes | `sender-error.txt` is written. The task starts it again within 15 minutes, and IT gets one line about it. | Usually nothing |
| The computer restarts | Both tasks start again and the same setup carries on | Nothing |
| An app never installs | The item turns red, then the alert "Running late" goes out, and "Setup failed" after 48 hours with the computer on | Nothing |
| The computer is off for a night, a weekend or a holiday | The time does not count. The setup goes on, for 14 days at most. | Nothing |
| A progress file is damaged, or the power fails during a save | The second copy is used. The audit log says `repaired`. | Nothing |
| Both copies are damaged, or the progress file is gone | The audit log says `damaged`. The sender puts the setup together again from the audit log, so a finished setup stays finished and is tidied up. If the window lost its own progress, it goes on with the same setup. | Exact times, and how long the computer was on. A setup logged by an older Touchdown only comes back at that person's next event. |
| A report that waits to be sent is damaged | It is made again from the audit log, also a policy answer. The audit log says `repaired`. If that is not possible, IT gets a line with its number. | Windows' own words with that line, and the reason a person gave for declining |
| The drop folder cannot be written | A policy answer waits in `state.json` and is tried again | Other notes from that moment |
| Somebody keeps the drop folder open, so it cannot be read | The notes wait and the rest goes on. After 2 minutes IT gets one line | Nothing |
| **On the way** | | |
| No network, or a proxy that inspects traffic | Reports wait on the computer. The audit log says `send-delayed`. | Nothing for 7 days after the result, with the computer on for 48 hours of them. Then it cleans up, and the local log is the only record. It never cleans up while a policy answer is unsent. |
| On for 48 hours without a connection, with nobody signed in | The waiting setup is closed. Its reports stay and are sent later. | Nothing |
| The certificate is missing or refused | `403`. It keeps trying. | Same as no network |
| The online checklist is missing, broken or refused | The computer keeps the checklist it has | Nothing |
| **In Azure** | | |
| Intune lookup or storage is down | `503`. Computers keep their reports and try again. | Nothing. Some events may appear twice in the history. |
| Key Vault is down | Reports are still accepted. The alerts wait in the queue and are tried 8 times. | Nothing, if someone runs `Azure\Restore-TouchdownQueue.ps1 -Restore` within 7 days |
| `alerts.json` is damaged | No alert goes out. Each one is tried 8 times, for about 15 minutes, and the app log says "is damaged". The list from before is not used instead | Nothing, if someone repairs the list and restores the queue within 7 days |
| One place in `alerts.json` cannot be used, or its link is missing | The other places get their alerts. The app log says which one. Live shows a count | The alerts for that place |
| Teams, Slack or email is too busy or down (HTTP 408, 429, 500 or 503, or no connection) | The alert waits and is tried again. The app log says "is busy or cannot be reached" | Nothing, for 6 days |
| `access.json` or `alerts.json` cannot be copied to `touchdown-access` during an update | Until the move is complete, the old one still counts, but nothing can be changed. The app log says "could not be moved to touchdown-access". Run the update again | Nothing |
| Log Analytics is down | Tried 8 times, then moved to `touchdown-history-poison` | Nothing, if someone runs `Azure\Restore-TouchdownQueue.ps1 -Restore` within 7 days. Azure keeps it that long. |
| Teams, Slack or email gives no clear answer (HTTP 502 or 504, or a timeout) | Tried 3 times in about an hour. Then counted as dropped, and Live shows it | Perhaps that alert. It can also have arrived, even more than once |
| Teams, Slack or email refuses an alert | Tried 8 times, then moved to `touchdown-notify-poison`. Live shows a count | Nothing, if someone runs `Azure\Restore-TouchdownQueue.ps1 -Restore` within 7 days |
| The daily summary cannot be sent | See [the daily summary](#the-daily-summary). Reports and other alerts are not affected. | That email, after a little over 2 hours. `Send-TouchdownReport.ps1` can send it later. |
| An alert place was removed | Its waiting alerts are dropped, with a warning in the app log | Those alerts |
| SignalR is down | Live still asks for data itself | Nothing |
| Group tags cannot be read | The site is the approximate location. A warning in the log. A new permission can take a day to start working, because Azure keeps the old sign-in for a while | Nothing |
| The location cannot be looked up | Computers without a tag have no site. Everything else works | Nothing |
| The web app is down | Nothing else is affected | Nothing |
| The numbers cannot be read | Metrics says so and shows nothing, never the numbers of another period. Live goes on | Nothing |
| Azure moves the apps to another server, or starts them again | The relay and the pages are away until they started, mostly 1 to 4 minutes. Reports wait on the computers, alerts come late. `-Check` warns for 7 days when a start was broken off | Nothing |
| The relay is down | Computers keep their reports and try again. Live says that no check was made for 45 minutes. Azure sends an email, if you turned on `-TroubleEmail` | Nothing for 7 days, as with no network |

### Known weak points

These are in the current code:

- **Modern Standby.** While the window or the sender runs, a gap of more than 5 minutes counts as 5 minutes. If the window was closed, Windows' own count is used, and it was not tested whether that leaves out Modern Standby on every computer.
- **A clock that was wrong by more than 14 days and is corrected while the sender does not run** leaves an unfinished setup one hour.
- **Some times still use the calendar.** `Detect-Touchdown.ps1` does when someone signed in and the checklist never started, because then nothing has counted yet.
- **A frozen window is not noticed.** The checks and the sender are watched, but not the thread that draws the window.
- **The rule that protects policy records is not locked.** Someone with enough rights in Azure can shorten or remove it. See `Azure\azuredeploy.json`. Older versions and deleted files are kept for 30 days as well, but the same person could turn that off.
- **An unanswered policy keeps Touchdown installed.** If the person never accepts, it stays on the computer without a time limit. See `Get-TdNextStep` in `Client\Touchdown.Sender.ps1`.
- **Taking the online checklist away does not bring back the built-in one.** Computers keep the last good copy. To go back, upload the built-in checklist.
- **The remediation cannot bring back a platform script.** If Touchdown's files are gone, it clears the version so Intune installs the Windows app again. Intune does not normally run a platform script again once it has succeeded. In that case the remediation says "NOT fixed".

---

## 10. Troubleshooting

For the Azure side, start with `.\Start-TouchdownSetup.ps1 -Check`. It shows OK, WARN or FAIL for each part, and what to do. For one computer, start with `C:\ProgramData\Touchdown\Logs\Touchdown.log`. CMTrace shows problems in color.

| What you see | Look at | Likely reason and what to do |
|---|---|---|
| No window, and no `C:\ProgramData\Touchdown` | `Status` in `HKLM\SOFTWARE\Touchdown` | `skipped`: the computer was already in use. To test anyway, run `Install-Touchdown.ps1 -AnyDevice`. No key at all: Intune has not installed it. Check the assignment. |
| Installed, but no window | `%LOCALAPPDATA%\Touchdown\error.txt`, and both tasks under `\Touchdown\` | The setup screens may still be up, or it is waiting for `waitForProcess`. If the tasks are missing, install again. |
| The window never finishes | The item that is still open | The item is `required` but not assigned to this computer, or its name in the checklist does not match the installed app |
| The computer is not on Live | `touchdown-audit.jsonl`: look for `send-delayed` | See the next three rows. If the audit log says `sent`, pick 30 days: it may have been heard from more than 7 days ago. More than 200 new setups from one computer in 24 hours are dropped: search `FunctionAppLogs` for "DROPPED". |
| `send-delayed` with `HTTP 403` | `touchdown-logs`, table `FunctionAppLogs`, search "Refused" | It gives the reason. For an unknown issuer, run `Azure\Export-IntuneCa.ps1` on that computer, add the result to `intune-ca.pem` and deploy again. For "not in this tenant's Intune": a computer that was just wiped can still use its old Intune record for a moment, and that is harmless. If it goes on, check that the computer is enrolled there. |
| `send-delayed` with another message | Network and proxy | Turn off SSL inspection for the relay address. If `hasCertificate` is `false`, Intune enrollment is not finished. |
| `send-delayed` with `HTTP 503` | `FunctionAppLogs`, search "Report failed" and "HELD BACK" | "Report failed": the relay could not reach Intune or storage. "HELD BACK": the computer reached a [daily limit](#53-how-the-relay-checks-the-computer), and sends the rest later. |
| Live says "No contact" | Is the computer on and online? | It is off, asleep, offline or was reset |
| Live says that Touchdown itself needs a look | The note at the top says what | Refused reports: see the row about `HTTP 403`. Alerts or history that could not be sent: repair the reason, then run `Azure\Restore-TouchdownQueue.ps1`. It shows what is waiting and changes nothing until you add `-Restore`. A certificate that ends: run `Export-IntuneCa.ps1` on a new computer and deploy with that file |
| A line "Touchdown had a problem with ..." | The rest of the line, and `sender-error.old.txt` on that computer | It is about Touchdown itself, not about an app. The rest of the setup goes on |
| No alerts | Configurator, Alerts, send a test | If the test works, check which types the place gets, then the count of alerts that wait on Live. If not, search `FunctionAppLogs` for "Nothing was sent" or "was not sent". A new mailbox permission can take 2 hours to work. The alert "Ready to work" waits until the person finishes or closes the window. One computer sends at most 30 alerts in 24 hours. |
| No daily summary | `FunctionAppLogs`, search "daily summary" | "No setups on": there was nothing to say. "failed": it gives the HTTP code. "may or may not have arrived": send it with `Send-TouchdownReport.ps1`. Nothing at all: check that the place has `daily` in its types, with `Set-TouchdownWebhook.ps1 -List`. |
| A change to the online checklist does not show | `Set-TouchdownChecklist.ps1 -CheckOnly` | Computers ask every 15 minutes, and an open window keeps its old checklist. If one line is not allowed, the whole checklist is refused. |
| Events missing from the history | `touchdown-history-poison` | Log Analytics refused them or was unavailable. New events can also take a few minutes to show. |
| Someone cannot open the pages | Enterprise application `Touchdown live view`, then People in the Configurator | They need to be in both. An admin invitation that ran out counts as a viewer |
| A page gives error 500 | `FunctionAppLogs`: it names a missing file or mark | The upload was not complete. Run the update again |
| The pages do not open right after an update | Wait 10 minutes | New access in Azure needs that time |
| The Configurator says your alerts are not here yet | They were set up with a script, before the Configurator had them | Run the update once more. Until then the old ones keep working, and nothing can be added |
| The Configurator says links cannot be saved yet | The web app does not know the name of the Key Vault | Run the update again |
| A test from the Configurator does not arrive | Wait a minute. Then look at the channel, and if the workflow in Teams or the webhook in Slack still exists | Make a new link and replace it with Edit |
| Everybody is locked out | `Azure\Set-TouchdownAdmin.ps1 -StorageName <records account>` | Makes you an admin. If the list is damaged it says so, and `-StartOver` starts a new one |
| Someone in the right group is refused | `FunctionAppLogs`, search "too many groups" | Add the person by name. Otherwise check that the group is assigned to the app and that the person is a direct member |
| The Configurator says a web address is still the example one | The help desk link in Wording, and the policy link in Policy | Replace the address with CHANGE-ME in it, or empty the help desk link |
| Another program stays in front of the window | Did the person use something else, or press a button in Touchdown, just before? | Then it counts as their choice. The same goes for programs from the Windows folder and programs running as administrator. Clicking Touchdown brings it back. |
| The build says a setting is still an example address | The setting it names, like `brand.ticketUrl` | Replace the address with CHANGE-ME in it in `touchdown.json` |
| Published, but computers keep the old look | The Touchdown version on the computer | An older Touchdown refuses a checklist with a setting it does not know. Replace the script in Intune with the newest one |
| The Configurator refuses every button that opens a program | Is `builtin.json` in `touchdown-config`? | Run Setup and choose "Make the script for Intune again". Or run `Set-TouchdownChecklist.ps1` once |
| The Configurator says Touchdown may not read your apps yet | Did somebody turn on "Look up apps in Intune"? `-Check` says so | Turn it on in Setup. After that, wait: Azure can keep the old answer for up to a day. Typing an app in works |
| Times say UTC | The time zone in the settings of the relay is not known | Run `Deploy-TouchdownRelay.ps1` with `-TimeZone` |
| The deployment says a place cannot be moved | One of your alerts has a link or a setting the new list does not take | Nothing was changed, and alerts still work. Repair or remove that place with `Set-TouchdownWebhook.ps1`, then run it again |
| The deployment warns that Azure does not list a function. It waited 12 minutes for that | That app in the Azure portal, under Functions | Restart the app and wait a minute |
| The deployment says that an app still answers with the old version | That app in the Azure portal, under Log stream: "Site started." | Wait 15 minutes. If it does not say that, restart the app. Then run the deployment again to finish |
| The deployment could not confirm that the new code runs | The same place | Wait a few minutes, then run Setup with `-Check` |
| `-Check` says that Azure broke off a start | That app in the Azure portal, under Log stream: "Site startup probe failed" | Nothing when it was once, or before an update. If it goes on, give `touchdown-plan` a larger size, such as B2 with two processors |
| `-Check` says that the relay runs another version than Azure is set to | The time of the last update | An update stopped halfway. Choose Update or Repair in Setup |
| `-Check` says that Azure answers, but Touchdown in the app is not running | That app in the Azure portal, under Overview and Log stream | Restart the app and wait 5 minutes. If it stays, choose Update or Repair in Setup |
| One computer is stuck | Run the remediation on it from Intune | The checklist starts over. Waiting reports are kept and sent first. |
| Do not disturb stays on | `%LOCALAPPDATA%\AutopilotDND\Disable-DND-Once.log` | The log has each try. It stops after 3 sign-ins. |

Ready-made history searches are in `Azure\queries.kql`.

**Never turn off "client certificate required" on the relay.** Without it, a caller could fake the certificate.

**How the remediation decides.** `Remediation\Detect-Touchdown.ps1` calls a computer stuck if the setup failed, a task is missing, it is not finished after that person had 4 hours with the computer on and awake, or someone signed in over 4 hours ago and the checklist never started. A computer waiting for its first sign-in is not stuck, and nothing happens while something moved in a person's setup in the last hour, or when the computer was off or asleep and came back less than an hour ago. The sender counts the hours. When the sender is not running, the script adds the time since it last looked, back to the last start of Windows at most, so a computer where the sender itself is stuck is still found. The fix script checks the same again. It also uses nothing from the Touchdown folder unless SYSTEM or an administrator made it. Notes in `Drop` that nobody read yet are removed, except policy answers.

---

## 11. The separate Intune scripts

Touchdown works without these. Each is added to Intune on its own.

| Script | Runs as | What it does |
|---|---|---|
| `Intune\DoNotDisturb\Disable-DND-Once.ps1` | Installs as SYSTEM, works as the person | Adds the task `\Autopilot - Disable Do not disturb Once`. At sign-in it turns Do not disturb off, and checks until 2 minutes after the desktop shows. Then it leaves the person's choice alone. Its own notes call it experimental. |
| `Intune\Open-CompanyPortal.ps1` | Installs as SYSTEM, works as the person | Adds a startup shortcut that opens Company Portal once per person. It tries for up to 15 minutes, then again at the next sign-in. |
| `Intune\Remove-StartupDelay.ps1` | The person | Removes the wait Windows adds before startup programs |
| `Intune\Add-CompanyPortalShortcut.ps1` | SYSTEM | Puts Company Portal on everyone's desktop |
| `Intune\SyncShortcut` | Installs as SYSTEM | Puts "Sync with Intune" on everyone's desktop. It starts the task `\Intune Sync Now`, which runs as SYSTEM. Users can start that task but not change it. |

**How they connect to Touchdown**

- `startTasks` in the checklist names tasks the sender starts at sign-in. The test checklist uses it for Do not disturb, because Windows can hold back sign-in tasks for minutes.
- The detailed log reads the Do not disturb result from the registry, so it shows on Live.
- An item with `autoOpen` makes Touchdown open a Store app itself. The test checklist does this for Company Portal.

---

## 12. Setup, build, test and lab tools

All scripts need PowerShell 7.5 or newer, unless it says something else. Those that ask for a tenant stop when you sign in to another company.

**Setup and care**

| Tool | What it does |
|---|---|
| `Setup.cmd` | Finds PowerShell 7 and starts the script below. Says how to get PowerShell 7 when there is none |
| `Start-TouchdownSetup.ps1` | The guided setup, and later update, check, alerts, script and remove. One sign-in with `Az.Accounts`. Finds Touchdown in Azure, so it needs nothing from the folder it ran in before. Saves its plan, build log, check and summary in `Output` |
| `Azure\Touchdown.Setup.ps1` | The conversation of the script above |
| `Azure\Touchdown.Health.ps1` | The list of `-Check` |
| `Azure\Touchdown.Checklist.ps1` | Reads and publishes the online checklist, for Setup and `Set-TouchdownChecklist.ps1` |
| `Azure\Deploy-TouchdownRelay.ps1` | Builds or updates everything in Azure, with one sign-in. See [deploying with more options](#deploying-with-more-options) |
| `Azure\Touchdown.Remove.ps1` | Takes Touchdown out of Azure and Entra. Lists what goes and what stays, and asks for the name of the company. Never deletes policy records. `-ListOnly` only shows the list |
| `Azure\Touchdown.Graph.ps1` | Loaded by the other scripts: every question to Entra, with the Azure sign-in |
| `Azure\Export-IntuneCa.ps1` | Saves the public Intune certificates the relay trusts. Works in Windows PowerShell too |

**Alerts, checklist, people and records**

| Tool | What it does |
|---|---|
| `Azure\Add-TouchdownAlerts.ps1` | Sets up alerts in Teams or by email, and the daily summary. It asks questions and sends a test. Changes the same list as the Configurator. A second place with the same name never replaces the first silently: it asks |
| `Azure\Set-TouchdownWebhook.ps1` | Adds, lists, tests or removes a Slack, Teams or email place. Changes the same list as the Configurator. When it replaced a place with the same name, it says so |
| `Azure\Set-TouchdownMailbox.ps1` | Lets the relay send from one mailbox only. Shows what it will do, asks first, and checks that another mailbox is refused. `-Remove` takes it away. If it is another mailbox now, it says which one and asks before it changes that, also with `-Yes`. `Add-TouchdownAlerts.ps1` runs it |
| `Azure\Send-TouchdownReport.ps1` | Sends the daily summary of one day to one email place now |
| `Azure\Restore-TouchdownQueue.ps1` | Tries alerts and history again that failed 8 times. Shows them first, and changes nothing without `-Restore`. `-SkipOlderThanHours` leaves old ones, `-Queue` picks alerts or history |
| `Azure\Set-TouchdownChecklist.ps1` | Checks the online checklist and publishes it, and keeps the old copy. `-CheckOnly` only checks. `-PolicyFile` uploads a policy document, so each record can keep a copy. Use PDF or Word: a web page never gets a fingerprint. Also uploads the built-in checklist as `builtin.json`, for the Configurator to compare with, but only after the checklist itself is online. Asks first when somebody published a newer one in the Configurator since your file was last changed (`-Force` does not ask). `-BuiltInPath` says where that one is, if it is not the last package built here. Your account gets access to the checklist only while it runs |
| `Azure\Set-TouchdownAdmin.ps1` | Makes someone an admin. For the first one, or when everybody is locked out. `-User sam@contoso.example` picks someone else than you |
| `Azure\Get-TouchdownRecord.ps1` | Finds policy records and downloads them. Only reads |

**Build and try**

| Tool | What it does |
|---|---|
| `Build-TouchdownPackage.ps1` | Checks the checklist, raises the version, signs if asked, and makes the app package and the platform script. See [building it yourself](#building-it-yourself) |
| `Dev\Show-Window.ps1` | Shows the window with pretend progress. Needs Windows PowerShell 5.1. `-Stage` holds one moment (`start`, `working`, `attention`, `stuck`, `done`, `policy` or `decline`), `-Theme Dark` is dark mode, `-Glass On -Wallpaper Stripes` shows the see-through look over a busy wallpaper, and `-Glass Off` the plain one |
| `Dev\Start-DevBuilder.mjs` | A pretend web app for trying all pages on your own computer. Run `node Dev\Start-DevBuilder.mjs` and open `http://127.0.0.1:8797/cases`. It lists every page with every case, such as 40 computers, nothing yet, an error or a viewer. Everything is made up and kept in memory, and nothing is sent to Teams or Slack |
| `Dev\design` | Tools for the look of the pages: `contrast.mjs`, `glass.mjs`, `parts.html`, the mock-ups, and `shoot.mjs`, which takes pictures of the pages (`node Dev/design/shoot.mjs <folder> <address>`) |
| `Dev\sample-apps.mjs` | The made-up apps of the pretend web app. `?apps=` picks what Intune says |
| `Dev\sample-alerts.json` | The example alerts for the pretend web app, made by the relay's own code from a made-up setup. `Dev\New-AlertSample.ps1` makes it again |
| `Dev\Start-DevRelay.ps1` | Runs the real relay code on your own computer with a made-up certificate, and keeps data in a folder. Open `http://localhost:8787/live`. See [a pretend setup](#a-pretend-setup) |
| `Dev\Start-DevSignalR.ps1` | A pretend SignalR for the one above, started with `-LiveUpdates` |

**Tests**

`Tests\Run-Tests.ps1` checks every script for typing mistakes, then runs every `*.Tests.ps1` it finds. The client and window tests run in Windows PowerShell 5.1, the others in PowerShell 7. It says how many passed, failed and were skipped. `-Except Client` leaves a suite out. All tests use pretend data and a pretend Azure, Entra, Intune, Key Vault, Exchange, Teams and person. Some need [Node.js](https://nodejs.org).

| Suite | What it tests |
|---|---|
| `Client`, `Window` | The sender, the checks, the installer, the checklist rules and the window |
| `Relay`, `Report`, `Sites`, `Metrics` | The relay, the daily summary, sites and the numbers |
| `Live`, `MetricsPage`, `Wall`, `Design` | The pages, their look, and that the words match those of the relay |
| `Tv` | Digital signage on a TV: the code, the limits, the cookie, the end of the access, that no private value is ever in an answer, and that nothing else opens without a sign-in |
| `Builder`, `BuilderPage`, `Access`, `Alerts` | Configurator on the server and in the browser, roles and invitations, alert places, and that a link never shows |
| `Azure`, `Setup`, `Health`, `Package`, `Remove` | The scripts that build, check, package and remove Touchdown |
| `Lab` | The test machines |

**Test machines**

| Tool | What it does |
|---|---|
| `Lab\New-TouchdownLab.ps1` | Makes Hyper-V test machines and gets them ready for Autopilot. Stops if signed in to the wrong tenant. Needs Hyper-V and the module `Microsoft.Graph.Authentication` |
| `Lab\Start-TouchdownTest.ps1` | Watches the test machines' screens, answers the installer questions and prints PASS or FAIL. It never types a password, pass or PIN |
| `Lab\New-TestPass.ps1` | Puts a Temporary Access Pass for a test user on the clipboard |
| `Lab\Test-TouchdownReadiness.ps1` | Says whether a version is ready for production. It checks `touchdown.json`, not the test checklist |

### Deploying with more options

Setup runs `Azure\Deploy-TouchdownRelay.ps1` for you. With `-Update` it also changes digital signage on a TV, the own address, the email about trouble and looking up apps in Intune: it shows what is there now, says what will be different, and passes `-WallTv`, `-CustomDomain`, `-TroubleEmail` or `-AppSearch` on. At the end it reads from Azure what really came of it. Run that script yourself for the choices Setup does not ask about:

```powershell
.\Azure\Deploy-TouchdownRelay.ps1 -TenantId <tenant> -SubscriptionId <id> -IntuneCaPath .\intune-ca.pem
```

You can run it again at any time. What you leave out stays the way it is now, and the script says what it keeps.

| Option | What it does |
|---|---|
| `-Location` | The Azure region. Choose it before the first run, because Azure cannot move it later. Left out: `southcentralus`, which is in Texas |
| `-TimeZone` | The time zone for alerts and days. First run: `America/Chicago` |
| `-ResourceGroup` | Another name than `rg-touchdown`, for a second Touchdown |
| `-RecordRetentionDays` | How long policy records are protected. First run: 365. To make it shorter than now, also add `-ShortenRecordRetention` |
| `-RunDays` | How long finished setups stay on Live and in Metrics. First run: 30. Policy records and the history are not touched |
| `-ReportHour`, `-ReportWhenQuiet` | When the daily summary goes out, and whether it also comes when there were no setups |
| `-ImagedAt:$false` | Turns the approximate location off. It stays off until you use `-ImagedAt`. Locations that were saved before stay until their setups are removed |
| `-WallTv` | Turns Digital signage on a TV on. Three addresses then open without a Microsoft sign-in. Off on a first run, and an update keeps what is there. `-WallTv:$false` closes them again. TVs that were added come back with the next `-WallTv`, if their time is not over |
| `-AppSearch` | Lets admins [look up apps in Intune](#apps-from-intune) in the Configurator. Gives the web app the right `DeviceManagementApps.Read.All`. Needs Privileged Role Administrator. Off on a first run, and an update keeps what is there. `-AppSearch:$false` takes the right away |
| `-CustomDomain touchdown.contoso.example` | An own name for the pages. See below. `-CustomDomain off` takes it away |
| `-SignInAppId <client ID>` | Which sign-in app in Entra is yours. Only when the script says it is not sure |
| `-RecordsLock` | A delete lock on the container with policy records. Off by default. `-RecordsLock:$false` takes it away. See [stronger protection](SECURITY-ARCHITECTURE.md#stronger-protection-for-policy-records) |
| `-LiveUpdates` | [Instant updates](Instant-Updates.md) for Live |
| `-TroubleEmail it@contoso.example` | See below. `-TroubleEmail off` removes it |
| `-OnlyFileCertificates` | Trusts only the Intune certificates in the file. Left out: the ones the relay trusts already stay too |
| `-RemoveUnknownSettings` | Does not ask before app settings that somebody added by hand are removed. Every run writes the whole list again |
| `-Package <folder>` | Puts an earlier upload back. Only the code changes |
| `-CheckOnly` | Only asks Azure whether the plan is valid |
| `-PassThru` | Gives the addresses back to another script |

**An email when Touchdown itself is in trouble.** With `-TroubleEmail`, Azure sends an email when the relay's timer has been silent for an hour, when the relay refused 20 or more reports in an hour, or when an alert could not be sent. Setup asks for the address. It comes from Azure Monitor, so it also works when the relay is down. It is off by default, because Azure charges for the three rules: about $1.50 a month together. An installation from before 1.3.0 has two of them. An update adds the third, and says so with the cost (about $0.50 a month) before anything changes. Check the Azure pricing calculator for your region.

**An own name for the pages.** With `-CustomDomain touchdown.contoso.example` Live is at `https://touchdown.contoso.example/live` and the TV page at `/tv`. It needs two DNS records, which only your company can make:

| Record | Name | Value |
|---|---|---|
| CNAME | `touchdown.contoso.example` | `touchdown-live-<suffix>.azurewebsites.net`, straight, without a proxy in between |
| TXT | `asuid.touchdown.contoso.example` | The ID the script shows. It proves the name is yours |

The script shows both and checks them. While they are not right, it stops and nothing is changed, so run it again when they are. If your domain has CAA records, allow `digicert.com`. Then it adds the name, asks Azure for the free certificate, adds the address to the sign-in app, and builds. Links in alerts use the new name. The name Azure gave keeps working. If there is no certificate in time, everything stays on the name from before. A TV has to be added again under the new name, because its cookie belongs to one name. The relay has no own name. **Delete both DNS records when you take the name away or remove Touchdown.** Azure renews the certificate as long as the CNAME stays.

**Was the Key Vault deleted?** Azure keeps its name for a while. The script asks if it may bring the old one back.

**Was an app deleted and made again?** Run the script again. It gives the new app its rights and tells you about the old ones that are left. If you send alerts by email, also run `Add-TouchdownAlerts.ps1` again.

### Building it yourself

Setup makes a script that is not signed, with the checklist that is online. On a first setup that is the starter one. If nothing is online, it uses the checklist from the last script or a file you choose. Build it yourself to sign it, to use the Windows app instead of the script, or to change what the built-in checklist allows.

Setup marks the resource group with the tag `touchdown-setup`: `started` during a first setup, until the checklist is online, and `removing` while Touchdown is being removed. That is how it knows what to continue when it was closed halfway.

```powershell
.\Build-TouchdownPackage.ps1 -Edit -RelayUrl https://touchdown-relay-xxxx.azurewebsites.net
```

- `-Edit` opens `touchdown.json` in Notepad. Save it, then press Enter in PowerShell. `-ConfigPath` uses another file.
- Put your own addresses in `ticketUrl` (help desk) and `linkUrl` (policy). Nothing is built while one still says CHANGE-ME. If you have no help desk website, take the `ticketUrl` line out.
- `-CertificateThumbprint` signs with a code signing certificate on this computer. The new computers must already trust it as a Trusted Publisher.
- Each build raises the last number of the version. `-Bump None` keeps it.
- `-Upload -TenantId <tenant>` puts the Windows app in Intune but does not assign it. It signs in first and refuses a version that is not higher than the one in Intune. The new number is saved only after the upload worked. This needs `Install-Module Microsoft.Graph.Authentication -Scope CurrentUser`.
- Assign the app as Required, and let the Enrollment Status Page wait for it. With Autopilot device preparation, also add it to the app list of the policy.

After a build, publish the checklist, so the Configurator knows what the new built-in one allows:

```powershell
.\Azure\Set-TouchdownChecklist.ps1 -StorageName <records account>
```

### Test machines in Hyper-V

```powershell
.\Lab\New-TouchdownLab.ps1 -TenantId <test tenant> -ProductionTenantId <production tenant> -IsoPath C:\path\your.iso -GroupTag <tag> -Count 2 -VMFolder C:\VMs
```

This makes the machines, waits for your ISO to upload the hardware hash, sets your group tag, waits for the Autopilot profile, and restarts each one into setup. You sign in as a test user. Then this runs the test. You enter the pass and PIN when it says YOUR TURN:

```powershell
.\Lab\Start-TouchdownTest.ps1 -User <test user> -SubscriptionId <id>
```

- **Your ISO must point at the test tenant.** The tenant is set inside its upload script, not here. If the ISO shows a tag menu, pick no tag. The lab sets the right one afterward.
- Classic Autopilot with group tags is the default. `-Mode DevicePrep` is for Autopilot device preparation.
- `-TenantId <test tenant> -Remove` removes the machines. It asks before each one.

### Ready for production

Build the version you want to release first, and sign it. A hand test only counts for the version it was done on.

```powershell
.\Lab\Test-TouchdownReadiness.ps1 -List
.\Lab\Test-TouchdownReadiness.ps1 -Record reboot -Result pass -Note "TD-AP-1"
.\Lab\Test-TouchdownReadiness.ps1 -TenantId <test tenant> -SubscriptionId <id> -LiveViewUrl https://touchdown-live-xxxx.azurewebsites.net
```

The first shows the hand tests, the second records one, and the third gives the verdict. It says READY only when every check passed on the exact version you are about to release.

### A pretend setup

This runs the real window and the real sender against a pretend relay on your own computer. Start `pwsh -File .\Dev\Start-DevRelay.ps1` first. Make a folder with a copy of `touchdown.json`, a copy of `touchdown.schema.json` and an empty `Drop` folder inside. Set `relayUrl` in that copy of `touchdown.json` to `http://localhost:8787`. Then, in two windows:

```powershell
powershell -ExecutionPolicy Bypass -File .\Client\Send-Touchdown.ps1 -Root C:\path\folder -NoCleanup
```

```powershell
powershell -STA -ExecutionPolicy Bypass -File .\Client\Start-Touchdown.ps1 -Root C:\path\folder -Force -StatePath C:\path\folder\state.json
```

`Lib` holds the helpers these scripts share. The client runs on Windows PowerShell 5.1. The relay and the web app run on PowerShell 7.6 in Azure.
