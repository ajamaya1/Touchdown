# Touchdown architecture

This describes Touchdown **as it works today**, traced from the code. The package version is 1.1.7: built, but not yet tried on a computer.

For an IT Security review, start with [SECURITY-ARCHITECTURE.md](SECURITY-ARCHITECTURE.md).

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

---

## 1. Overview for everyone

When someone gets a new work computer, Windows sets it up over the internet and installs their apps. That can take a while, and it is hard to tell what is finished.

**For the person,** Touchdown shows a small checklist window at the desktop. Each item turns green when it is done. Some items need the person, such as signing in to OneDrive, and have a button. A company policy can be one of the steps. The person ticks a box and accepts it, or declines it if you allow that.

**For IT,** a web page shows every setup heard from in the last 7 days and refreshes every 3 seconds. Teams, Slack or email can get a message when a setup starts, finishes, takes too long or fails, and when a policy is accepted or declined. A searchable history is kept for a year by default. Each policy answer also gets its own printable record.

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
- **It cleans up after itself.** When the first person is done, only the logs and a small registry note stay in the shared locations. If there is a policy, it stays until the policy is accepted.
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
        RS["Records storage<br/>online checklist, policy records"]
        SR["SignalR<br/>optional"]
        LV["Live page app"]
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
        RS -->|records| LV
    end
    INT["Intune"] -->|installs| PC
    S -->|HTTPS and device certificate| R
    R -->|checklist| S
    R -->|is this device ours?| INT
    CH["Teams, Slack or email"]
    IT["IT staff"] -->|Microsoft sign-in| LV
    SR -.->|instant updates| IT
```

The history and notify functions are part of the relay app. They are drawn on the arrows to keep the picture simple.

| Folder | What is in it |
|---|---|
| `Client` | Everything that runs on the computer |
| `Relay` | The relay app. The shared code is in `Relay\Modules\Touchdown.Relay` |
| `LiveView` | The live page app |
| `Azure` | The Azure template and the setup scripts |
| `Intune` | Separate scripts that go well with Touchdown |
| `Remediation` | An Intune remediation that finds and restarts stuck setups |
| `Lib`, `Dev`, `Tests`, `Lab` | Build helpers, local tools, tests and test machines |
| `touchdown.json` | The checklist. `touchdown.test.json` is the one for the test tenant |
| `touchdown.schema.json` | The rules a checklist must follow |

**The functions in the two apps**

| App | Function | What it does |
|---|---|---|
| Relay | `Events` and `EventsApi` | Take reports from computers, at `/events` and `/api/events`. Both run the same code. |
| Relay | `Config` | Hands the online checklist to computers, at `/api/config` |
| Relay | `History` | Moves events from the history queue to Log Analytics |
| Relay | `Notify` | Sends the messages in the notify queue. It looks for new ones at least every 2 seconds (`maxPollingInterval` in `host.json`), so an alert leaves right after the report that caused it |
| Relay | `TestAlert` | Sends the test message an admin asks for on the Alerts tab. It takes only the id of a place and a time from the queue, and drops anything older than 10 minutes |
| Relay | `Watch` | Every 15 minutes: counts what could not be delivered, and removes old runs |
| Relay | `Report` | Every 15 minutes: checks whether a daily summary is due, and puts it in the notify queue |
| Live page | `Page` | The web page, at `/board` |
| Live page | `Live` | The data for the page, at `/live` |
| Live page | `LiveOlder` | The runs last heard from 7 to 30 days ago, at `/live/older`. No logs |
| Live page | `Metrics` | The Metrics page, at `/metrics` |
| Live page | `MetricsData` | The numbers for that page, at `/metrics/data?days=1`, `7` or `30`. No names of people or computers |
| Live page | `Negotiate` | A ticket for instant updates, at `/negotiate` |
| Live page | `Record` | One policy record to read or print, at `/record/<number>`. Admins only |
| Live page | `Me` | Who is signed in and their role, at `/api/me` |
| Live page | `Builder` | The page where an admin changes the checklist, at `/builder`. A viewer is sent to `/board` |
| Live page | `BuilderData` | The checklist online now, the versions before it and the access list, at `/api/builder` |
| Live page | `BuilderVersion` | One older checklist, at `/api/builder/version?name=<name>` |
| Live page | `BuilderPublish` | Puts a changed checklist online, at `/api/builder/publish` |
| Live page | `BuilderAccess` | Saves who is an admin and who is a viewer, at `/api/builder/access` |
| Live page | `BuilderAlerts` | The places alerts go to and the example messages, at `GET /api/builder/alerts`. Never a link |
| Live page | `BuilderAlertSave` | Adds or changes one place, at `POST /api/builder/alerts` |
| Live page | `BuilderAlertRemove` | Removes one place, at `/api/builder/alerts/remove` |
| Live page | `BuilderAlertTest` | Asks the relay for a test message, at `/api/builder/alerts/test`. One a minute for each place, 10 an hour in all |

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
    S->>R: Is there an online checklist?
    R->>S: The checklist, if there is one
    S->>R: setup: installed and reporting
    R->>T: Page shows "Device setup", and a "started" message goes out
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
    R->>T: "accepted" message, and a policy record is saved
    W->>S: done (the person finishes or closes the window)
    S->>R: done
    R->>T: "completed" message
    S->>S: Everything is sent: remove all but the logs
```

A setup is called a **run** and has its own ID. The run begins when Touchdown is installed. The first person to sign in takes over that same run, so the total time on the page includes device setup.

Only time that the computer is on and awake counts. If nobody signs in for 48 of those hours (`giveUpHours`), the sender stops reporting the waiting computer but stays ready. If somebody did sign in and it still is not finished after 48 of those hours, the run is marked failed. Their time starts when they sign in, not when the computer was prepared. There is also a final limit: 14 days on the calendar, however little the computer was on. A computer that comes back after that still gets one hour first, so a run never fails while the computer starts.

If the person declines the policy, a `declined` report goes out instead, and the window asks again at the next sign-in. See [the policy step](#46-the-policy-step).

---

## 4. On the computer

### 4.1 How it gets there

`Build-TouchdownPackage.ps1` makes two files that install the same thing:

| File | How Intune uses it |
|---|---|
| `Output\Touchdown-PlatformScript.ps1` | A platform script. Intune runs these before apps, so Touchdown lands early and can report on device setup. |
| `Output\Touchdown.intunewin` | A normal Windows app (Win32). Intune sees it as installed when `Version` in the registry is high enough. |

The platform script must be set to run as SYSTEM, in 64-bit PowerShell, with the signature check off. The check can be on when you build with `-CertificateThumbprint` and the computers already trust that certificate as a Trusted Publisher before the script arrives. The build only uploads the app. The platform script is added to Intune by hand. Steps (`New-TdPlatformScript` in `Lib\Touchdown.Build.ps1`):

1. The whole package is inside the script as text. The script checks its SHA-256 fingerprint. This catches damage, but not tampering, because the fingerprint sits in the same file. When the script is signed, the signature covers the package too.
2. It unpacks into a new folder under `C:\Windows\Temp` that only SYSTEM and administrators can open.
3. If the scripts inside are signed, it puts each signature back at the end of its script. The files are then exactly the signed ones.
4. It runs `Install-Touchdown.ps1`, then deletes the folder.

**Size.** Intune takes a platform script of less than 200 KB. Unsigned it is about 120 KB. Signed it is about 165 to 180 KB, depending on the certificate. Each signature is 13 to 17 KB of text and nearly the same as the others, but as text a zip cannot see that. So the build takes the signatures off and keeps them together in one file, `signatures.bin`, inside the package. The build says how much room is left. If the script is still too big, the build warns you and still makes the app package.

### 4.2 What the installer does

`Client\Install-Touchdown.ps1`, in order:

1. Switches to 64-bit PowerShell if needed.
2. Closes off logs that an older version left readable.
3. If the first person already finished, it only updates the version number and stops. The version number never goes down.
4. Checks that the computer is new. New means nobody has signed in yet, or the first person did so less than 24 hours ago. The accounts Windows uses during setup and the built-in Administrator do not count. A computer that is not new gets `Status = skipped` and `Version`, and nothing else.
5. If the same version is already there and whole, or a newer one is, it leaves it alone.
6. Stops the old tasks and programs.
7. Protects against a planted folder. A link is removed. A folder with an untrusted owner is renamed to `Touchdown.untrusted-<time>`.
8. Creates each folder together with its permissions, so nobody can get in between, and copies the files. An update keeps runs, logs and unsent reports. A folder or file inside `Private` or `Logs` that someone else made is moved to `Touchdown.untrusted-<time>`.
9. Adds the event log source and the two scheduled tasks, and starts both.
10. Clears the list of app problems, and writes `Version` last, because that is what tells Intune the install worked.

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
- It is one page, in this order: what the person does, the apps that install by themselves, then the policy. A part with nothing in it is not shown.
- The size follows the checklist and the screen (`Get-TdLayout`). More than 6 apps get two columns and more than 16 get three, if the screen is wide enough. A short screen gets two columns from 4 apps. It scrolls only when it does not fit, and the bar with the buttons at the bottom always stays in view.
- Checks run every `checkSeconds` (5 by default) on their own thread, so the window does not freeze.
- An item can check for a running program, a service, a Store app, an installed app, an MSI, a file, a registry value, OneDrive (see below), or the result of a script.
- An item past its `timeoutMinutes` turns red, but can still go green. If the sender found out from Intune's logs why an app failed, the red row says so. If everything left is red, the window says some apps did not finish and offers a ticket button.
- `timeoutMinutes`, `overdueMinutes`, `slowAfterMinutes` and the time shown in the window count only while the computer is on and awake (`Add-TdUsedTime`). Nights, weekends and sleep do not make a row late. A restart loses a minute at most. "Setup started" is still the real clock time.
- A yes or no to the policy is kept in `state.json` until its note for the sender is really on the disk (`Send-Answer`). If that fails, it is tried again every 5 seconds while the window is open, and then at the next sign-in. The sender counts the same answer once.
- If someone signs out or shuts down while the finished window is still open, the next sign-in reports that setup is complete and that the window was closed (`Send-Leftover`). The window does not open for that.
- Closing early is fine, unless the policy must be answered. It comes back at the next sign-in.
- **It comes back in front when something covers it by itself** (`Update-TdFront`, twice a second). When another program opens over a fifth of the window or more, and the person has not pressed one of Touchdown's buttons in the last minute or used anything else in the last 30 seconds, Touchdown goes back in front without taking the keyboard. Everything else counts as the person's own choice and stays in front.
  - Clicking or typing in a window makes it theirs. Touchdown then stays behind it for as long as that window exists.
  - It goes in front of the same window 3 times at most, so two windows never keep fighting.
  - It never goes in front of a program from the Windows folder (sign-in, Hello, permission and Explorer windows are there), or one it may not look at, such as a program running as administrator. It stays below windows that are set to be always on top.
  - It does nothing while it is minimized, or while the computer is locked.
  - A click or a key is noticed because Windows reports input while the mouse stands still. Touchdown sees only that there was input, never which key. It does not use a keyboard hook, and none of this is saved or sent.

**The OneDrive check** (`Test-TdOneDrive`) turns green only when all of this is true. The row and the log say which part is missing.

1. **Signed in.** OneDrive is running, and its work account (`Business1` in the registry) has an email address and a sync folder that exists.
2. **Backed up,** only with `"backup": true` on the check. Windows says Desktop, Documents and Pictures are inside that folder. Without the setting this part is skipped.
3. **Syncing.** Windows is asked with [CfGetSyncRootInfoByPath](https://learn.microsoft.com/en-us/windows/win32/api/cfapi/nf-cfapi-cfgetsyncrootinfobypath) what OneDrive last reported. Idle or busy is good. Lost connection, stopped or an error is not. With idle, the backed-up folders must also be marked as cloud folders. If there is no report, or it says not connected, the step is green only when Windows marks every one of those folders (or the OneDrive folder itself) as [in sync with the cloud](https://learn.microsoft.com/en-us/windows/win32/api/cfapi/ne-cfapi-cf_placeholder_state).

Good to know:

- **It never guesses.** If Windows gives no answer, the step stays open. After its `timeoutMinutes` (60 in the sample) it turns red. Once everything left is red the person can close the window, also when the policy must be answered. It can still go green later.
- Once green it stays green, unless the item has `"latch": false`.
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
| `words` | Your own headings, row words, button texts and decline question, at most 200 characters each. The names are in `touchdown.schema.json`. Left out: our wording. `{n}` in `reasonAsk` becomes the smallest number of characters. |

- A picture in the checklist wins over `logo.png` and `icon.png` in the Client folder.
- Each picture is at most 40,000 characters of text. One that is broken, not a PNG, or over 1000 pixels on a side is left out, and the window opens without it.
- The logo and colors change along when Windows changes its look while the window is open.
- With `signOutOnDecline` on, the warning about being signed out and losing unsaved work always comes before your `declineText`. It cannot be changed.
- Screen readers hear your words too. The log always keeps our wording, so it can be searched.
- A Touchdown from before these settings refuses an online checklist that has them. Update the computers first.

### 4.5 The online checklist

You can change the checklist in Azure without a new package, on the builder page (`/builder`) or with `Azure\Set-TouchdownChecklist.ps1`. The copy in the package is the built-in one. The code is in `Client\Touchdown.Config.ps1`. The builder uses that same file, so it refuses exactly what a computer would refuse.

1. The sender asks the relay for it every 15 minutes, and sooner after a failure. It never holds up the window.
2. It checks the whole checklist before using it: at most 256 KB, and the same rules as the built-in one. One bad line and all of it is refused.
3. A good copy is saved as `touchdown.online.json`. A window that is already open keeps the checklist it started with.
4. If the relay cannot be reached, or has no checklist, the computer carries on with what it has.

**What an online checklist cannot do.** It cannot change the relay address or the version. A program to open, an item that opens by itself, a task to start or a script to run must already be in the built-in checklist. New buttons can only open `https` links. File checks only look at the computer's own drives.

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

Agreeing counts when the person ticks the box and clicks Accept. After a decline, the window asks again at the next sign-in. Nobody who accepted is asked again when the policy changes.

### 4.7 The sender

`Client\Send-Touchdown.ps1` goes round in a loop. It checks twice a second whether a log got longer or the window left a note, and starts the next round when there is something to do, or after 3 seconds at most:

1. Starts the window if someone just signed in, plus any tasks named in `startTasks`.
2. Reads new notes from the drop folder. Notes that could not be handled are tried again about every 3 seconds.
3. Looks at Windows and Intune for news (`Touchdown.SetupLog.ps1`), in two ways:
   - **A quick look**, as soon as one of Intune's log files gets longer or an event we care about is written. It reads only what is new. Its lines go out before the full look starts.
   - **A full look** at everything: also the registry, running and installed programs, and health. It pauses at least twice as long as the look took: 2 to 5 seconds, and 5 seconds when nothing happened for 2 minutes.
4. Gives up on runs that are too old: `giveUpHours` with the computer on, or 14 days (`Stop-TdOldRun`).
5. Sends what is waiting, at most one round of reports every 2 seconds (`$breathe`), so a busy setup does not flood the relay. While a run is active, or finished but the policy is not answered, it also says "still here" every 2 minutes.
6. When the first person is done, writes the result to the registry and cleans up.

With nothing to do for 10 minutes it stops. The task starts it again.

**How fast.** Measured with made-up lines and a pretend relay that needs about 1.2 seconds to answer, on a computer made twice as slow: a line typically reaches the relay after 2.4 seconds, and 1 in 10 takes longer than 4.7. Before this change that was 8.9 and 13.5. Not measured yet on a real setup. The live page adds its own wait of up to 3 seconds, or less with instant updates.

**Kept cheap.** An event log is searched only when it has a new event with a number we use (`$script:EventIds`), and every 5 minutes to be safe. What was already said (`said.json`) stays in memory and is saved before new lines are queued, otherwise about every 30 seconds. After a restart the sender reads from the saved place again and repeats nothing. Waiting goes by a stopwatch, so a clock that is set back during setup does not stop it.

**What the detailed log reads:** Intune's own log files, the setup screen status and app states in the registry, Windows event logs, installed programs, and the computer's health until setup is finished: every 30 seconds for about the first 2 hours, then every 5 minutes, later every 30 minutes, and 500 lines at most. The processor number is the average since the last health line, and only the first one is a snapshot. From an install command it sends only the program or package file name and the names of switches and properties. Every value becomes `***`. **Left out on purpose:** what scripts print, values in command lines, location, internet address, Wi-Fi and VPN names, and names of local accounts.

**App problems.** When Intune's logs say why an app failed, the sender saves the reason in `HKLM\SOFTWARE\Touchdown\Problems`, one value per app. It removes the value when the app is fixed.

**Script results.** Intune's log gives an exit code without saying which script it belongs to. The sender gives it to the script that started last, but never to one whose result is already in the registry. Health scripts write the same kind of line.

**When it cleans up,** with `runFor` set to `firstUser`:

| How it ended | What happens |
|---|---|
| Finished, and the policy accepted if there is one | Cleans up once the window was closed on the finish screen and everything is sent |
| Finished, but the policy is declined or not answered | Stays installed and keeps asking. **There is no time limit.** |
| Finished, no policy, but the window was never closed | The next sign-in reports it as closed. If nobody signs in again: cleans up after 7 days, see below |
| Failed | Cleans up once everything is sent. It waits up to 7 days for a window that is still open, see below. |
| The relay cannot be reached | Cleans up 7 days after the result, see below, but never while a policy answer is unsent |

"7 days" here is two limits, and both have to be over: 7 days on the calendar, and `giveUpHours` (48) with the computer on since the result. So a computer that was switched off for a week does not clean up as soon as it starts.

**Which result ends up in the registry.** A finished setup wins (`Get-TdMainRun`). If a second person signs in later and never finishes, their own run is marked failed, but `Status` stays `completed` and the result page stays.

With `everyUser` it stays installed.

### 4.8 Every file and registry location

"Users" means everyone who can sign in to the computer. SYSTEM and administrators have full access to everything in this table.

**Touchdown itself**

| Location | What it is | Users can | After cleanup |
|---|---|---|---|
| `C:\ProgramData\Touchdown` | Program files, `touchdown.json`, `touchdown.schema.json`, and optional `logo.png`, `icon.png` and `Checks` | Read | Removed |
| `C:\ProgramData\Touchdown\touchdown.online.json` | The last good online checklist, without the relay address and message wording | Read | Removed |
| `C:\ProgramData\Touchdown\Drop` | Notes from the window | Add files, not list them | Removed |
| `C:\ProgramData\Touchdown\Private\Queue\<run>` | Reports not sent yet, one file each. `Held` inside it has policy answers the relay refused. | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\Queue\<run>.info` | What is needed to send those reports if the run itself is gone | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\Runs\<run>.json` | Progress of each run | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\Runs\<run>.json.bak` | Second copy of the progress, used when the first is damaged | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\Runs\<run>.json.damaged` | Mark that both copies were damaged. Goes away when the run is put together again from the audit log | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\online.json` | Notes about the online checklist | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\setup-reported` | Remembers that this computer was already reported | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\policies.json` | The last 20 policies this computer's checklists had, to check what an answer says it was about | Nothing | Removed |
| `C:\ProgramData\Touchdown\Private\said.json` | What the detailed log has said, so it does not repeat itself | Nothing | Removed |
| `C:\ProgramData\Touchdown\Logs\Touchdown.log` | Log for people. Opens in CMTrace. Older part: `Touchdown.lo_` | Nothing | Kept |
| `C:\ProgramData\Touchdown\Logs\touchdown-audit.jsonl` | Audit log, one line per action. Older part: `touchdown-audit.old.jsonl` | Nothing | Kept |
| `C:\ProgramData\Touchdown\Logs\Touchdown-Certificate-<serial>.html` | A page showing the result | Nothing | Kept |
| `C:\ProgramData\Touchdown\Logs\sender-error.txt` | The last crash of the sender, if any | Nothing | Kept |
| `C:\ProgramData\Touchdown.untrusted-<time>` | A folder that was there before Touchdown and was not trusted | Unchanged | Kept |
| `%LOCALAPPDATA%\Touchdown\state.json` | This person's progress | Change their own | Kept |
| `%LOCALAPPDATA%\Touchdown\state.json.bak` | Second copy of it | Change their own | Kept |
| `%LOCALAPPDATA%\Touchdown\error.txt` | The last crash of the window, if any | Change their own | Kept |
| `C:\Windows\Temp\Touchdown-<id>` | Unpacked files while the platform script runs | Nothing | Removed right after install |
| `HKLM\SOFTWARE\Touchdown` | `Version`, `Status`, `NewDevice`, `InstalledBy`, `InstalledUtc`, `FinishedUtc`, `User`, `ResetToken` | Read | Kept |
| `HKLM\SOFTWARE\Touchdown\Problems` | Why an app failed, one value per app | Read | Removed |
| Event Viewer, Application log, source `Touchdown` | 1000 started, 1001 complete, 1002 taking too long, 1003 incomplete, 1004 a policy answer could not be handed over or saved (without the reason the person gave) | Windows' normal rules | Kept |
| `Cert:\LocalMachine\My` | The device certificate. Intune puts it there; Touchdown only uses it | Cannot use its key | Untouched |

`Status` is `Installed`, `completed`, `failed` or `skipped`. `InstalledBy` is `app` or `script`. The two logs start a new file at 5 MB and keep one older one. Touchdown does not encrypt its own files; that is left to disk encryption such as BitLocker.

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

A note with a policy answer that cannot be handled is tried again and never thrown away. Other notes are, after a day.

**Limits.** A run holds up to 2,000 events. Detailed log lines stop at 1,900, so they cannot push out the checklist. Health lines stop at 500 and download progress lines at 400 (`Test-TdLogRoom`), so at least 1,000 lines are left for what matters. Lines that are left out are not in the local logs either. One person can start 3 new runs in 24 hours and decline 20 times a day.

### 5.2 From the sender to the relay

`Send-TdQueue` posts up to 25 events at a time to `https://<relay>/events`, with the device certificate. The report also has the run ID, start time, user name, computer name, serial number, Windows build, Touchdown version and list of items.

| Answer | What the sender does |
|---|---|
| Success | Deletes the sent files |
| `400`, not readable | Sends them one by one. Deletes the bad ones and writes `refused` in the audit log. A policy answer is never deleted: it is set aside, the rest goes on, and it is tried again right away, then after 5 minutes, up to an hour apart. |
| A redirect | Never followed. Tried again like no answer. |
| Anything else, or no answer | Keeps them. Waits 5 seconds, then doubles the wait each time, up to 5 minutes. New notes from the window are tried at once. |

Rounds of reports start at least 2 seconds apart. More lines waiting than fit in one report (25) follow right behind it.

### 5.3 How the relay checks the computer

Azure requires a client certificate on the relay, but does not check who issued it. `Invoke-TdIngest` in `Relay\Modules\Touchdown.Relay\Touchdown.Relay.psm1` does that:

1. **Issued by Intune?** The certificate must be in date, meant for signing in, and lead back to a saved Intune root certificate. With no saved certificates, everyone is refused.
2. **Names a device?** The name on it must be an Intune device ID.
3. **Is it ours?** The relay looks that ID up in your Intune. The answer is remembered for 10 minutes, so a device removed from Intune can still report for that long.
4. **Is the report well formed?** Size (60,000 characters), number of events (25) and items (30), types and times are checked, and text is cleaned.
5. **Is it within the daily limits?** See the table below.

| Answer | When |
|---|---|
| `403` | Steps 1 to 3 fail |
| `400` | Step 4 fails |
| `503` | Intune or storage cannot be reached, another report for the same run is still being handled, or a daily limit is reached. The computer keeps everything and tries again. |

**Limits for one computer in 24 hours**

| What | Limit | After that |
|---|---|---|
| New runs that send messages | 10 | Later runs are saved, but start without a message |
| New runs that are saved | 200 | The rest is dropped, except policy answers |
| Messages | 30 | No more messages |
| Messages about policy answers | 10 | No more of these messages |
| Policy records | 40 | `503`. All reports from that computer wait. |
| Events | 5,000 | `503`. All reports from that computer wait. |

Certificate revocation lists are not checked. The Intune lookup does that job.

`/api/config` does steps 1 to 3 as well, so only your own computers get the online checklist.

**What is proven, and what is not.** The device ID is proven. The computer name and serial number come from Intune when Intune has them. **The user name, event times and results come from the computer.** A normal user cannot report as someone else, but a local administrator could. A policy record shows the reported name next to the primary user Intune has for the computer, and says whether they match. Nothing else compares the two.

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
        P["Live page"]
        G --> ST
        ST --> P
    end
    B["IT person's browser"]
    C["Teams, Slack or email"]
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

**A second run.** Azure sets back what a template leaves out, so the script first reads what is there and gives it back: the region, the log workspace, the kind and network limits of both storage accounts, the size of the server and the trusted Intune certificates. Tags, network limits of the Key Vault and app settings that somebody added by hand are not kept.

**Role assignments.** Azure refuses a second assignment for the same person or app, role and place, also under another name. It also refuses to give an existing assignment to another app. So the script leaves out each one that is there already and is exactly the same. On a second run a missing one gets a new name, because the usual name can belong to an app that was removed. Old assignments are counted and never removed.

**A deleted Key Vault** keeps its name until its retention ends. The script asks before it brings the vault back, and stops if the answer is no. Azure does not bring back its role assignments, so the script makes them again.

### 6.1 What the relay does with a report

1. Compares it with the saved run and keeps only events with a new number.
2. Saves a policy record for each policy answer.
3. Looks up the group tag and the approximate place, when they are not known yet. If that fails, the report goes on without them.
4. Saves the run in the `Runs` table, but only if nobody else changed it in the meantime.
5. Puts the new events in the history queue.
6. Puts one message per matching channel in the notify queue.
7. Saves a mark of how far the queues got.
8. If instant updates are on, tells the open live pages. If that fails, nothing else is held up.

If it stops halfway, the computer sends the report again and the relay carries on from the mark. Something can be repeated, but should not be lost.

- **History function** (`Relay\History`) writes the events to Log Analytics.
- **Notify function** (`Relay\Notify`) looks up the place, reads its link from Key Vault, posts the message, and records in the history that it was sent.
- **TestAlert function** (`Relay\TestAlert`) does the same for a test from the Alerts tab. It never tries again: a late or double test only confuses.
- **Watch function** (`Relay\Watch`) counts what is in the two `-poison` queues, so the live page can show a note. Then it removes up to 100 old runs.
- **Report function** (`Relay\Report`) queues the daily summary when it is due. See [the daily summary](#the-daily-summary).

#### Site and "Imaged at"

The code is in `Relay\Modules\Touchdown.Relay\Touchdown.Sites.ps1`.

| What | Where it comes from | Tried again |
|---|---|---|
| Group tag | The Autopilot devices in Intune, by the serial number Intune has. Only an exact serial number counts. Two computers with the same number and different tags: no tag | Every 5 minutes at most, for 24 hours |
| Approximate place | The public internet address of the report, looked up by Azure in the `touchdown-logs` workspace | Every 5 minutes at most, for the first hour |

- **The site** is the group tag. Without a tag it is the approximate place. It is worked out when the page asks, so a tag that is found later still wins. The group tag that a computer says about itself is shown with its details, but never decides the site.
- **An answer is final.** A laptop that is taken home keeps the place where its setup began. Changing a group tag in Intune counts for the next setup.
- **How the place is found.** The relay asks its log workspace `geo_info_from_ip_address`. Microsoft uses MaxMind GeoLite2 data for that. No other company sees the address. Addresses inside a network are not asked.
- **It never holds up a report for long.** One look-up gets 3 seconds. If the relay is not allowed to look something up, it writes one warning and rests for 10 minutes.
- **In the `Runs` table:** `GroupTag`, `ImagedAt` and `LookedUtc`. Not in messages, policy records, the daily summary or the history.

### 6.2 Messages

| Type | When it goes out |
|---|---|
| `started` | With the first `setup` event, during Autopilot. At the desktop when there was none. |
| `completed` | With `done`, when the person finishes or closes the window |
| `overdue`, `failed`, `accepted`, `declined` | Right away |

Each place picks its types. `declined` must be asked for. The list of places is in `alerts.json`, next to the checklist, and is remembered for 5 minutes. A link is read from Key Vault for every message, so a new one works right away. If the list or a link cannot be read, the report is still accepted and the messages wait in the queue.

A place can hide parts of a message: applications, after sign-in, scripts, security, policy, timing or computer. "Overview" and "Needs attention" always stay, and so do the title, the person and the line that says what to do.

A link must start with `https` and point to Teams workflows or Slack. This is checked when it is saved and again before each message. The relay does not follow a redirect.

**Setups from before `alerts.json`** have the whole list in one secret, `touchdown-webhooks`. The relay uses it exactly as before until `alerts.json` exists, and never after that. `Deploy-TouchdownRelay.ps1` moves the list once: first the links, then the file. If one place cannot be moved, nothing is moved, and the script says which place and why. The old secret stays where it is.

**"Ready to work" is short.** It has the title, a line with the model and serial number, and one line for each part: started, duration, apps, after sign-in, scripts, security and policy. Each line says how many went well, like "Apps: 3 of 3 installed", and names only what failed or is still open. A part without content has no line. The person is in the policy line. When that line is not there, they have a line of their own. Versions, times and the record number are on the live page and in the record. A place can hide a line, but never one with something wrong in it. Without technical details there is no model, serial number, scripts or security. `New-TdShortGroup` makes these lines.

The other five messages are built the same way:

1. **Title:** what happened and which computer, like "Taking too long: LDRY-1". A phone notification shows this first.
2. **The person,** with their email, or "Not signed in yet".
3. **One sentence** that says if there is anything to do. `started` has none.
4. **Groups of rows.** A group without content is left out, and every item is in one group only.

| Group | What is in it | Not in |
|---|---|---|
| Overview | Device name, model, serial, session start, duration and status. Always first, and in every message. `started` has no start or duration. Without technical details there is no model or serial. | |
| Needs attention | What failed or is still open, the reason in plain words, how often it was tried, and where the log is | `started`, `accepted`, `declined` |
| Applications | Apps from the checklist and other apps Intune installed, with versions | `started`, `accepted`, `declined` |
| After sign-in | Steps for the person, like Company Portal and OneDrive, with what the check says about them | `started`, `accepted`, `declined` |
| Scripts | How many finished. A failed one is under Needs attention. | `started`, `accepted`, `declined` |
| Security | Security tools from the checklist, then TPM, Secure Boot and BitLocker | `started`, `accepted`, `declined` |
| Policy | The answer, who, when and the record number | `started`, `overdue`, `failed` |
| Timing | How long device setup and the time at the desktop took. `failed` also has when it stopped | `started`, `accepted`, `declined` |
| Computer | Windows and group tag. `overdue` adds disk, memory and network. | |

`failed` ends with the last 10 log lines that are not already in a group. A list shows 10 items at most (8 under Needs attention) and counts the rest, like "And 12 more". What is still open is shown first.

**Which group an item is in.** The relay uses `group` (`app`, `person` or `security`) when a report has it for an item. Computers do not send it yet. Until then, an item with the word "security" in its name counts as security, an item that device setup waits for is an app, and so is one that reports a version or says it is not installed. The rest are steps after sign-in.

**Without technical details.** A channel set up that way gets no Computer, Scripts or Security group, and no versions, other apps, errors, reasons, logs or button to Intune. It also does not see why a policy was declined. `completed` never says why or how often a policy was declined, on any channel. The exact policy wording and its fingerprint are only in the record. Teams, Slack and email all show the same groups.

You can change the title and wording with `messages` in the online checklist. Email goes out through Microsoft Graph from one mailbox. `Azure\Set-TouchdownMailbox.ps1` gives the relay that right in Exchange, for that mailbox only.

#### The daily summary

One email every morning about the setups of the day before. Only email places with `daily` in their types get it. Nobody gets it without asking. The code is in `Relay\Modules\Touchdown.Relay\Touchdown.Report.ps1`.

- **When:** at 7:00 AM in the relay's time zone (`TOUCHDOWN_TIMEZONE`, the same as for every other message). Set another hour with `-ReportHour` in the deploy script (`TOUCHDOWN_REPORT_HOUR`). A new place gets its first one at the next 7:00 AM.
- **What:** the totals, then each setup: person, computer, serial, model, Windows version, start, finish, how long, result, apps that failed and are still not there and why (the same ones an alert would name), and the policy answer with its time, record number and file name. Setups that need somebody come first. The same rows are attached as a CSV file. A place without technical details gets no serial, model, Windows version, app errors or link to the live page. The reason for declining is never in it.
- **Which setups:** the ones where something happened that day: heard from for the first time, a new state, finished, or a policy answer. This goes by the relay's clock (`FirstSeenUtc`, `ChangedUtc` and `ChangeTimes` in the `Runs` table), so a wrong clock or a report that came a day late does not hide a setup. `ChangeTimes` has one time for each day something changed, up to 31 days, so a setup that changes again before 7:00 AM is still in the email about yesterday. A setup that takes two days can be in two emails. The result is the one at the moment the email is made.
- **Results:** the same as on the live page. When everything is done but the person declined, it says "Policy declined" and counts as needing attention. Without an answer it says "Waiting for the policy" and counts as still going.
- **No setups:** no email. `-ReportWhenQuiet` sends one that says so.
- **Large days:** the email shows about 90 KB of rows, and the file has up to 2 MB. The email says when something was left out. Looking in the logs for failed apps stops after 3 minutes.

**Once only.** A small row for each place in the `Runs` table (`relay`, `daily-...`) says which day was last and how it went. The relay claims the day there just before it sends, and only one copy of the relay can. After the claim:

| What Exchange or the network says | What happens |
|---|---|
| Accepted | Done |
| Refused, too busy (503), or no connection was made | The email did not leave. The queue tries 8 times, and the timer brings it back up to two more times. That is a little over 2 hours. |
| A timeout, another server error, or the relay stopped while sending | Nobody can tell whether it left. It is not sent again, and the app log says so. |

If the relay was down at 7:00 AM, the email goes out within 15 minutes after it is back. Up to 7 missed days are sent, the oldest first, one every 15 minutes. After a longer stop it starts again with the newest day. When a place is switched off, its row says `off` within 15 minutes. Switched on again, it gets only the last day, and not when that one was already sent.

**By hand.** `Azure\Send-TouchdownReport.ps1` sends any day to one email place now. It asks the relay through Azure, the same way as the test alert, so a computer cannot do this. It always sends something, and the next morning's email still comes.

### 6.3 Policy records

Each accept or decline becomes two files in the `policy-records` container: a page to print (`.html`) and the same facts as data (`.json`). The code is in `Relay\Modules\Touchdown.Relay\Touchdown.Records.ps1`.

- **What is in it:** who answered, the primary user Intune has, the computer and its certificate, when the relay received it and how far off the computer's clock was, the policy that was shown, and the answer with any reason.
- **Which policy:** the wording is matched by its SHA-256 fingerprint with the online checklist or an older copy of it. For a document behind a link, the record can point to the copy you uploaded.
- **Once only:** the same answer always gets the same number, so sending it twice does not make a second record.
- **Protection:** the relay can add records but not change or delete them. Azure also blocks changes for 365 days by default. **That rule is not locked,** so someone with enough rights in Azure can shorten or remove it.

A record proves which computer sent the answer. It does not prove who was sitting at it.

**Finding records.** `Azure\Get-TouchdownRecord.ps1` finds records by number, person, computer, serial number or date, and can download both files. It only reads, and needs the role `Storage Blob Data Reader` on the container. By number it opens one file. For anything else it lists the names, which takes one request for each 5,000 files, and then opens every record from the days asked for, one at a time. Expect about a minute for a thousand records, and 10 minutes or more for ten thousand. That is an estimate, not a measurement.

If that becomes too slow, the fix is an index: a small table with one row per record (number, person, computer, serial, time), written by the relay next to each record. It is not built. Until then the history can help: `TouchdownEvents_CL` has the record number, person, computer and serial of each `accepted` and `declined` event for as long as the history is kept.

### 6.4 Every Azure resource

| Resource | Name | Purpose |
|---|---|---|
| Resource group | `rg-touchdown` by default | Holds everything below |
| Storage account | `touchdown<suffix>` | Live status and queues. Also used by the two apps to run. Storage keys and public blobs are off. |
| Table | `Runs` | One row per run: current state plus recent log lines. Removed after 30 days without news (`-RunDays`). Unfinished runs stay 365 days. That includes runs where everything is done but the policy is still open or declined, or the window was never closed. A few small rows for the daily limits and the daily summary are never removed. Two small columns are for the Metrics page and the live page: `Account` (empty, `running` or `done`: the account part of Windows' setup screen) and `StatsJson` (when each part began and ended, which items were ever late, whether the setup was ever overdue or failed, and for up to 40 apps the install time and whether it failed). They go when the run goes. |
| Queue | `touchdown-history` | Events waiting for Log Analytics |
| Queue | `touchdown-notify` | Messages waiting for Teams, Slack or email |
| Queue | `touchdown-test` | Test messages asked for on the Alerts tab |
| Queues | `touchdown-history-poison`, `touchdown-notify-poison` | Made by Azure when something fails 8 times |
| Storage account | `touchdownrec<suffix>` | The records account, kept apart from the one the apps run from |
| Container | `touchdown-config` | The online checklist (`touchdown.json`), older copies in `history/`, the built-in checklist to compare with (`builtin.json`), who may do what (`access.json`), where alerts go (`alerts.json`, without the links), and uploaded policy documents in `policies/` |
| Container | `policy-records` | The policy records, by year and month |
| Log Analytics workspace | `touchdown-logs` | History and app logs. App logs are kept 30 days by default. A later deployment keeps your own number of days and daily limit. |
| Log Analytics table | `TouchdownEvents_CL` | Every event. Kept 365 days by default. |
| Data collection rule | `touchdown-events` | The way in to that table |
| Key Vault | `touchdown-<suffix>` | Secrets. Deleted ones can be brought back for 30 days. |
| SignalR (optional) | `touchdown-signalr-<suffix>` | Instant updates for the live page. Off by default. See [Instant-Updates.md](Instant-Updates.md). |
| Secrets | `alert-<id>` | The link of one Teams or Slack place. Written by the Alerts tab, `Add-TouchdownAlerts.ps1` or `Set-TouchdownWebhook.ps1`. Says `removed` after the place is removed |
| Secret | `touchdown-webhooks` | Only in setups from before `alerts.json`: the whole list with its links. Not used after the move |
| App Service plan | `touchdown-plan` | The Linux server both apps share. Basic (B1) by default. A later deployment keeps the size you chose. |
| Function app | `touchdown-relay-<suffix>` | The relay. Client certificate required. |
| Function app | `touchdown-live-<suffix>` | The live page. Microsoft sign-in required. |
| Sign-in settings | On the live page app | Sends people to Microsoft sign-in |
| Publishing policies | On both apps | Turn off user name and password uploads |
| Diagnostic settings | `to-logs`, on both apps | Send app logs to `touchdown-logs` |
| Role assignments | 16, or 18 with SignalR | The access listed in [section 8](#8-who-can-access-what) |
| Custom roles | 4, or 6 with SignalR | Rights smaller than Azure's own roles offer, such as "add a record, but not change it" or "save a link, but not read it" |

In Microsoft Entra, not in the resource group:

| Object | Purpose |
|---|---|
| App registration `Touchdown live view` | Sign-in for the live page. Your company only. It has no secret. |
| Its enterprise application | The list of people who can open the page |
| Two managed identities | How the apps sign in to other services without passwords |
| Graph permission `DeviceManagementManagedDevices.Read.All`, on the relay's identity | Lets the relay look up devices in Intune |
| Graph permission `DeviceManagementServiceConfig.Read.All`, on the relay's identity | Lets the relay read group tags |

### 6.5 Encryption

- **On the way:** HTTPS only, TLS 1.2 or newer, on both apps and both storage accounts.
- **Stored:** Azure's standard encryption with Microsoft's keys. The template does not set up your own keys.
- **Network:** The template does not limit access by network. Access depends on sign-in and roles.

### 6.6 What information is kept

User sign-in name, email address, computer name, serial number, make and model, Windows version, installed programs, app and script results, health readings, policy answers with any reason, and times. It is stored in the `Runs` table, in Log Analytics, in the policy records and in the logs on the computer. Queues hold it briefly, and Teams, Slack or email get part of it.

---

## 7. The live page

**Signing in.** Azure handles Microsoft sign-in before any Touchdown code runs. Two lists decide who gets in, and a person needs both:

1. **Entra.** Only people and groups assigned to the `Touchdown live view` enterprise application can sign in.
2. **The access list**, `access.json`, which admins change on the builder page. It gives each person or group a role.

| Role | Can |
|---|---|
| `admin` | Everything: the live page, policy records, reasons for declining, the checklist, the access list |
| `viewer` | The live page. No policy records, record numbers or reasons, also not in the log or in instant updates |

- A line for the person themselves wins over their groups. So you can make one member of an admin group a viewer. Without a line of their own, someone in several groups gets the highest role any of them gives.
- A person is matched by object ID. A line with only an address matches the sign-in name once. Then the ID is filled in, so someone who gets that address later does not get the role.
- Groups are matched by object ID. Entra only tells Touchdown about groups that are assigned directly to the app, and only for their direct members. People in a group inside that group do not count. *Not proven here: this is how Microsoft describes it, and it was not tried in a real tenant.* Assigning groups to an app also needs Entra ID P1.
- If someone is in too many groups, Entra leaves the groups out. That person is then not matched through a group, and the log says so. Add them by name.
- No access list yet: everyone who gets past Entra is a viewer and nobody is an admin. On the list: their role. Not on it: refused. If the list cannot be read or is damaged, nobody gets in.
- The live data remembers the list for up to 30 seconds. The builder, policy records and `/api/me` read it every time.

The deployment makes the person who runs it the first admin, but only when there is no list. `Azure\Set-TouchdownAdmin.ps1` makes someone an admin when everybody is locked out.

**Getting data.**

1. `/board` returns the page, one file: `LiveView\Page\index.html`.
2. The page asks `/live` for data every 3 seconds, or every 30 seconds when its tab is in the background. With [instant updates](Instant-Updates.md) connected, it asks every 10 seconds and changes as soon as news comes in.
3. `/live` reads the `Runs` table with the app's own identity, which can read tables but not change them. It returns runs **heard from** in the last 7 days. The prepared answer stays in memory for 2.5 seconds after it is ready, so many open pages cost one reading. Admins and viewers each have their own. The answer says how old it is (`ageMs`), so the page never puts it over a newer instant update. Policy records are never kept this way.
4. Log lines are only sent for the run that is open, up to 600. They are read for each request and not shared. "Download log" gets every line the table still has, in CMTrace format.
5. For an admin, a run with a policy answer has a link to its record, which opens at `/record/<number>`. The page asks `/api/me` for the role once. An admin also gets the link "Change Touchdown". If `/api/me` does not answer, the page looks the way it always did, and the server still refuses what is not allowed.
6. Instant updates come without record numbers and reasons. The page keeps the ones it already has for the same answer, and an admin's page asks `/live` for the rest.
7. `/live/older` gives the runs last heard from 7 to 30 days ago, without logs. It has the same shape and the same rules for each role as `/live`. The page asks for it only when someone picks 30 days. The answer is shared for 60 seconds, one for each role.
8. `/live?log=<run>` also works for a run in that older list. It is then added to the answer, with its log. A number that is not in either list adds nothing.

**Publishing from the builder.**

1. The page sends the whole checklist, and the ETag of the one it started from.
2. The app checks the role, that the request came from its own page, and the size (300 KB at most).
3. The relay address and the version are taken from the checklist that is online, never from the page.
4. The checklist is checked with the code computers use, and compared with `builtin.json`. Any problem comes back in plain words, and nothing is saved.
5. The checklist online now is copied to `history/`. If that fails, it stops.
6. The new one replaces it, but only if nobody else changed it in between. Its metadata holds the object ID of the person.
7. One line goes to the function log: `AUDIT <time> <object id> publish done`.

Computers get it the next time they ask, within about 15 minutes.

Instant updates go to every open page. So they never contain a record number, or what a computer wrote about declining. An admin's page gets those from `/live`, a few seconds later.

Every computer is one row: computer, person, status, progress, time and when it started. A click on the row opens the whole way, the apps and scripts, the live log and "Download log".

The progress bar goes through stages: Started, ESP, Apps, Account setup, Desktop, Verification, Policy and Complete. Only the stages your company uses are shown. There is no Policy stage when the checklist has no policy, and Account setup says Skipped only once the desktop is there, because only then is it certain. A setup from before Touchdown kept account setup does not show that stage. The bar never goes back while the page is open, and only a finished computer reaches 100%.

The page has three tabs, each with a count: In progress, Needs attention and Finished. A computer moves from tab to tab by itself. Searching looks in all of them, and the counts show where the match is. A link from a message opens the tab that computer is in, with its details open.

The counter at the top is for the last 1, 7 or 30 days. A computer that is still being set up is always shown, whatever period is picked. The first 7 days come with every answer. Older computers are asked for at `/live/older`, only when someone picks 30 days, and again every 5 minutes. The typical time is the middle one of all finished setups, so one very slow computer does not change it much. The Metrics page shows the average instead, so the two numbers differ.

The page can also show and filter by [site](#site-and-imaged-at). It does so when at least one computer has one. An opened computer shows "Imaged at (approximate)".

The page says nothing about its connection while it works. When the connection is lost, it says so at the top, with the time of the last update.

When a computer was set up again, for example after it was wiped, the older setup says Replaced. It is under no tab and in no count. A search finds it under Finished. The page goes by the Intune device or the serial number, never by the name alone. Two people who share one computer both stay, unless it was set up from the start in between. The page also shows a note when messages or history could not be delivered.

The table keeps up to 1,000 lines each for device setup and the desktop, and fewer if the lines are long. Health readings and download progress go first. Log Analytics has the full history.

**What the states mean**

| On the page | Meaning |
|---|---|
| Setting up the computer | Step 1. Installed, and the apps that come before sign-in are still installing |
| Going to the desktop | Step 2. Those apps are there, and nobody is at the checklist yet |
| Person is setting up | Step 3. The person has the checklist |
| Waiting for the policy | Step 4. Every required item is done, and the policy has no answer yet. |
| Window not closed yet | Step 4, when the checklist that is online has no policy. Every required item is done, and the window is still open. |
| Replaced | An older setup of a computer that was set up again |
| Policy declined | The person said no. It stays under Needs attention until they accept. |
| Gone quiet | No news for more than 10 minutes, or for a day after someone closed the window for later. The page works this out itself. |
| Window closed | The person closed it before the end |
| Taking too long | Past `overdueMinutes`, 120 by default |
| Finished | Every required item is done, and the policy is accepted. Without a policy: the window was closed at the end. |
| Not finished | Gave up after `giveUpHours` with the computer on, 48 by default, or after 14 days |

### The Metrics page

`/metrics` shows numbers over the last 1, 7 or 30 days: computers set up, average time, how many finished without help, sites, issues, network speed, policy answers, computers per day, time per model and per stage, weekdays and apps. Admins and viewers see the same.

The page asks `/metrics/data` once for each period. The answer is one short line for each setup, without a person, a computer, a serial number or an ID. The page adds the lines up, so it can pick a site without asking again. The answer is shared for 60 seconds. 90 days is not offered, because finished runs are only kept 30 days.

**What counts**

- **Set up** means that every required app and sign-in is done. The day is the day that happened, in the time zone from `TOUCHDOWN_TIMEZONE`.
- **Needed help** means one of these: an app did not install, an item was late at any time, the setup was overdue or failed, the computer went quiet, the policy was declined or never answered, or account setup was still running at the end.
- A setup that is still going well is not counted yet. One that has all its apps and waits for its person is not counted either, because it may still be in its box.
- When a computer was set up again, only the newest setup counts. The rule is the same as on the live page.
- **Network speed** comes from the health line that a computer writes during setup, every 30 seconds at first and less often after about 2 hours. It is the traffic at that moment. The relay keeps the highest download and upload of each run, and the page shows the average of those for each site, and the slowest computer. It is what setup used and not a speed test, so the connection itself can be faster. Setups from before this was kept have none.
- **Average time** goes from the start of the run to the moment every required item was done.

**The stages**

| Stage | From | To |
|---|---|---|
| ESP | Touchdown lands on the computer | The first app starts |
| Apps | The first app starts to download or install | Windows says device setup is finished |
| Account setup | Windows starts the account part | Windows says it is finished. Missing when a company skips that part |
| Desktop | The setup screens are finished | The checklist opens for the person |
| Verification | The checklist opens | Every required item is done |
| Policy | Every required item is done | The first answer to the policy |

An app's install time includes its download and every try.

**Clocks.** A new computer's clock can be hours off. Each report says what time the computer thought it was, so the relay takes the difference off before it keeps a time. A time is left out when it is negative, longer than 12 hours, or longer than the relay has known the computer plus one hour. Every average says how many computers it rests on.

Runs from before this was kept still count. They have a total time, and sometimes the last two stages, but no other stages and no app times.

Sites are the same as on the live page. When no computer has one, everything about sites is hidden.

### The builder page

`/builder` is one file, `LiveView\Builder\index.html`. It loads nothing from other sites.

| Tab | What an admin can change |
|---|---|
| Look | Logo, logo for dark mode, taskbar icon, company name, color, light or dark |
| Wording | The headings, the help line, the help desk link, and every small word in the window |
| Apps | The order, names, help texts, required or optional, time limits, and the OneDrive backup check. Add an app by typing its exact name, or remove one |
| Policy | On or off, a link or typed in, and the rules for accepting and declining |
| Timing | When the window opens, how long it waits, and who sees it |
| Alerts | Which Teams or Slack channel gets which alerts, what the messages show, and a test. Email places can be changed, not added |
| People | Who is an admin and who is a viewer |
| Publish | The list of changes, problems to fix first, and earlier versions |

- **The drawing** next to the settings shows the window with made-up details. Tap a part to go to its setting. It is a drawing, not the real window, so small things can look different.
- **What the page does not show stays as it was.** It changes the checklist it was given. The wording of messages, start tasks, Intune names, what a button opens and settings it does not know are sent back untouched. The one exception: the link behind a button that opens a single web page can be changed.
- **Pictures** are made smaller in the browser and saved as PNG inside the checklist: a logo at most 360 by 64, the icon 64 by 64, each at most 40,000 characters. SVG files are not taken.
- **Changes that are not published** are kept in that browser, and offered the next time. This is only the checklist, never the list of people or the alert places.
- **Alerts are saved right away** with their own Save button. They are not part of publishing, and they count for every computer from that moment.
- **The link of a channel** is only in its own hidden box and in the one request that saves it. The box is emptied after saving, cancelling, going to another tab, or when someone else saved first. A saved link is never shown again. It can only be replaced.
- **The example message** on the Alerts tab is made from made-up messages the server sends. The page draws them with the same text in the same order as the relay sends to Teams, Slack or email. A test compares the two. Colors and spacing are a drawing, so small things can look different.
- **Two admins at once.** If someone else published first, nothing is sent. The page gets their version, puts this admin's changes on top, and asks to check and publish again. If both changed the same setting, this admin's one is used. The Alerts tab does the same with the place that is open. The link has to be pasted again.
- **Going back.** "Use this one" loads an earlier version. Computers get it after it is published.
- **New settings and older computers.** A Touchdown without support for a logo, icon, theme or own wording refuses the whole checklist and keeps its last good one. The page warns the first time one of these is used.

The page cannot add a mailbox for alerts, or change the words of the alerts, the policy document or anything in Intune.

---

## 8. Who can access what

| Who | Can | Cannot |
|---|---|---|
| Person on the computer | See the window, add notes to `Drop`, read the checklist and the app problems | List `Drop`, open `Private` or the logs, use the certificate |
| Administrator on the computer | Everything on that computer, including faking reports from it | Report as another device |
| The sender (SYSTEM) | Everything on that computer. Get the online checklist from the relay. | Read anything else from Azure |
| Relay identity | Blobs, queues and tables in the main storage account; read the online checklist; add and read policy records; read secrets; send to Log Analytics; read Intune devices; send email from the one alert mailbox, if you set that up | Change or delete policy records, change anything in Intune, send from any other mailbox |
| Live page identity | Read tables; read policy records; read, add and change files in `touchdown-config`; save secrets in Key Vault; add messages to the queue `touchdown-test`; all blobs in the main storage account, which the app needs to run | Read, list or delete secrets, delete in `touchdown-config`, other queues, Intune, changing tables or records |
| Viewers on the live page | See all runs heard from in the last 7 days, download logs | Open policy records, see reasons, change anything |
| Admins on the live page | The same, open policy records, change the online checklist, the access list and where alerts go, and send a test | Change the relay address, add a program or task the built-in checklist does not have, change records, see a saved link, add a mailbox |
| The person who ran the setup | Read and change secrets in Key Vault, change files in `touchdown-config`, open the live page | |
| Others with rights in the subscription | Whatever their Azure role allows, including the history | |
| Members of the Teams or Slack channel, or people who get the emails | See the messages | |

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
| An app never installs | The item turns red, then an "overdue" message, then "failed" after 48 hours with the computer on | Nothing |
| The computer is off for a night, a weekend or a holiday | The time does not count. The run goes on, for 14 days at most. | Nothing |
| A progress file is damaged, or the power fails during a save | The second copy is used. The audit log says `repaired`. | Nothing |
| Both copies are damaged | The audit log says `damaged`. The sender puts the run together again from the audit log, so a finished setup stays finished and is tidied up. | Exact times, and how long the computer was on. A run logged by an older Touchdown only comes back at that person's next event. |
| The drop folder cannot be written | A policy answer waits in `state.json` and is tried again | Other notes from that moment |
| **On the way** | | |
| No network, or a proxy that inspects traffic | Reports wait on the computer. The audit log says `send-delayed`. | Nothing for 7 days after the result, with the computer on for 48 hours of them. Then it cleans up, and the local log is the only record. It never cleans up while a policy answer is unsent. |
| On for 48 hours without a connection, with nobody signed in | The waiting run is closed. Its reports stay and are sent later. | Nothing |
| The certificate is missing or refused | `403`. It keeps trying. | Same as no network |
| The online checklist is missing, broken or refused | The computer keeps the checklist it has | Nothing |
| **In Azure** | | |
| Intune lookup or storage is down | `503`. Computers keep their reports and try again. | Nothing. Some events may appear twice in the history. |
| Key Vault is down | Reports are still accepted. The messages wait in the queue and are tried 8 times. | Messages that fail 8 times move to `touchdown-notify-poison` |
| `alerts.json` is damaged | Nothing goes out. The messages are tried 8 times, for about 15 minutes, and the app log says "is damaged" | Messages that fail 8 times move to `touchdown-notify-poison`. The list from before is not used instead |
| One place in `alerts.json` cannot be used, or its link is missing | The other places get their messages. The app log says which one | The messages for that place |
| Log Analytics is down | Tried 8 times, then moved to `touchdown-history-poison` | Not in the history until someone puts it back. Azure keeps it there for 7 days. |
| Teams, Slack or email is down | Tried 8 times, then moved to `touchdown-notify-poison` | That message |
| The daily summary cannot be sent | See [the daily summary](#the-daily-summary). Reports and other messages are not affected. | That email, after a little over 2 hours. `Send-TouchdownReport.ps1` can send it later. |
| A channel was removed | Its waiting messages are dropped, with a warning in the app log | Those messages |
| SignalR is down | The page still asks for data itself | Nothing |
| Group tags cannot be read | The site is the approximate place. A warning in the log. A new permission can take a day to start working, because Azure keeps the old sign-in for a while | Nothing |
| The place cannot be looked up | Computers without a tag have no site. Everything else works | Nothing |
| The live page is down | Nothing else is affected | Nothing |
| The numbers cannot be read | The Metrics page says so and shows nothing, never the numbers of another period. The live page goes on |

### Known weak points

These are in the current code:

- **Modern Standby.** While the window or the sender runs, a gap of more than 5 minutes counts as 5 minutes. If the window was closed, Windows' own count is used, and it was not tested whether that leaves out Modern Standby on every laptop.
- **A clock that was wrong by more than 14 days and is then corrected** leaves an unfinished run one hour.
- **Some times still use the calendar.** `Detect-Touchdown.ps1` does when someone signed in and the checklist never started, because then nothing has counted yet.
- **The rule that protects policy records is not locked.** Someone with enough rights in Azure can shorten or remove it. See `Azure\azuredeploy.json`.
- **An unanswered policy keeps Touchdown installed.** If the person never accepts, it stays on the computer without a time limit. See `Get-TdNextStep` in `Client\Touchdown.Sender.ps1`.
- **Taking the online checklist away does not bring back the built-in one.** Computers keep the last good copy. To go back, upload the built-in checklist.
- **The remediation cannot bring back a platform script.** If Touchdown's files are gone, it clears the version so Intune installs the Windows app again. Intune does not normally run a platform script again once it has succeeded. In that case the remediation says "NOT fixed".

---

## 10. Troubleshooting

Start with `C:\ProgramData\Touchdown\Logs\Touchdown.log`. CMTrace shows problems in color.

| What you see | Look at | Likely reason and what to do |
|---|---|---|
| No window, and no `C:\ProgramData\Touchdown` | `Status` in `HKLM\SOFTWARE\Touchdown` | `skipped`: the computer was already in use. To test anyway, run `Install-Touchdown.ps1 -AnyDevice`. No key at all: Intune has not installed it. Check the assignment. |
| Installed, but no window | `%LOCALAPPDATA%\Touchdown\error.txt`, and both tasks under `\Touchdown\` | The setup screens may still be up, or it is waiting for `waitForProcess`. If the tasks are missing, install again. |
| The window never finishes | The item that is still open | The item is `required` but not assigned to this computer, or its name in the checklist does not match the installed app |
| The computer is not on the live page | `touchdown-audit.jsonl`: look for `send-delayed` | See the next three rows. If the audit log says `sent`, check that it was heard from within 7 days. |
| `send-delayed` with `HTTP 403` | `touchdown-logs`, table `FunctionAppLogs`, search "Refused" | It gives the reason. For an unknown issuer, run `Azure\Export-IntuneCa.ps1` on that computer, add the result to `intune-ca.pem` and deploy again. For "not in this tenant's Intune", check that the device is enrolled there. |
| `send-delayed` with another message | Network and proxy | Turn off SSL inspection for the relay address. If `hasCertificate` is `false`, Intune enrollment is not finished. |
| `send-delayed` with `HTTP 503` | `FunctionAppLogs`, search "Report failed" and "HELD BACK" | "Report failed": the relay could not reach Intune or storage. "HELD BACK": the computer reached a [daily limit](#53-how-the-relay-checks-the-computer), and sends the rest later. |
| The page says "Gone quiet" | Is the computer on and online? | It is off, asleep, offline or was reset |
| No alerts | The Alerts tab, Send a test. Or `Add-TouchdownAlerts.ps1`, and pick the test | If the test works, check which types the place gets, then look in `touchdown-notify-poison`. If not, search `FunctionAppLogs` for "Nothing was sent" or "was not sent". A new mailbox permission can take 2 hours to work. |
| No daily summary | `FunctionAppLogs`, search "daily summary" | "No setups on": there was nothing to say. "failed": it gives the HTTP code. "may or may not have arrived": send it with `Send-TouchdownReport.ps1`. Nothing at all: check that the place has `daily` in its types, with `Set-TouchdownWebhook.ps1 -List`. |
| A change to the online checklist does not show | `Set-TouchdownChecklist.ps1 -CheckOnly` | Computers ask every 15 minutes, and an open window keeps its old checklist. If one line is not allowed, the whole checklist is refused. |
| Events missing from the history | `touchdown-history-poison` | Log Analytics refused them or was unavailable. New events can also take a few minutes to show. |
| Someone cannot open the live page | Enterprise application `Touchdown live view`, then the access list on the builder page | They need to be in both. After an upgrade only the person who deployed is on the access list |
| The Alerts tab says your alerts are not here yet | They were set up with a script, before this page | Run `Deploy-TouchdownRelay.ps1` once more. Until then the old ones keep working, and nothing can be added |
| The Alerts tab says links cannot be saved yet | The live app does not know the name of the Key Vault | Run `Deploy-TouchdownRelay.ps1` again |
| A test from the Alerts tab does not arrive | Wait a minute. Then look at the channel, and if the workflow in Teams or the webhook in Slack still exists | Make a new link and replace it with Edit |
| Everybody is locked out | `Azure\Set-TouchdownAdmin.ps1 -StorageName <records account>` | Makes you an admin. If the list is damaged it says so, and `-StartOver` starts a new one |
| Someone in the right group is refused | `FunctionAppLogs`, search "too many groups" | Add the person by name. Otherwise check that the group is assigned to the app and that the person is a direct member |
| The builder says a web address is still the example one | The help desk link on Wording, and the policy link on Policy | Replace the address with CHANGE-ME in it, or empty the help desk link |
| Another program stays in front of the window | Did the person use something else, or press a button in Touchdown, just before? | Then it counts as their choice. The same goes for programs from the Windows folder and programs running as administrator. Clicking Touchdown brings it back. |
| The build says a setting is still an example address | The setting it names, like `brand.ticketUrl` | Replace the address with CHANGE-ME in it in `touchdown.json` |
| Published, but computers keep the old look | The Touchdown version on the computer | An older Touchdown refuses a checklist with a logo, icon, theme or own wording. Give it the newest package |
| The builder refuses every button that opens a program | Is `builtin.json` in `touchdown-config`? | Run `Set-TouchdownChecklist.ps1` once |
| One computer is stuck | Run the remediation on it from Intune | The checklist starts over. Waiting reports are kept and sent first. |
| Do Not Disturb stays on | `%LOCALAPPDATA%\AutopilotDND\Disable-DND-Once.log` | The log has each try. It stops after 3 sign-ins. |

Ready-made history searches are in `Azure\queries.kql`.

**Never turn off "client certificate required" on the relay.** Without it, a caller could fake the certificate.

**How the remediation decides.** `Remediation\Detect-Touchdown.ps1` calls a computer stuck if the run failed, a task is missing, it is not finished after that person had 4 hours with the computer on and awake, or someone signed in over 4 hours ago and the checklist never started. A computer waiting for its first sign-in is not stuck, and nothing happens while something moved in a person's setup in the last hour, or when the computer was off or asleep and came back less than an hour ago. The sender counts the hours. When the sender is not running, the script adds the time since it last looked, back to the last start of Windows at most, so a computer where the sender itself is stuck is still found. The fix script checks the same again. It also uses nothing from the Touchdown folder unless SYSTEM or an administrator made it.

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
| `Build-TouchdownPackage.ps1` | Checks the checklist, raises the version, signs if asked, and makes the app package and the platform script. Refuses a checklist that still has an example address. `-Edit` opens the checklist and waits until you press Enter. `-Upload` puts the app in Intune but does not assign it. |
| `Azure\Deploy-TouchdownRelay.ps1` | Builds or updates everything in Azure. Moves an older list of alert places to `alerts.json` once. Keeps the region, the sizes and limits you changed, and the Intune certificates that are there. `-OnlyFileCertificates` trusts only the ones in the file. Stops when Azure and Entra are signed in as different people or companies. `-CheckOnly` only asks Azure whether the plan is valid. |
| `Azure\Export-IntuneCa.ps1` | Saves the public Intune certificates the relay trusts |
| `Azure\Add-TouchdownAlerts.ps1` | Sets up alerts in Teams or by email. It asks questions and sends a test. Shows the account and company first, and `-TenantId` makes it stop at another company. Changes the same list as the Alerts tab. Needs PowerShell 7.5. |
| `Azure\Set-TouchdownMailbox.ps1` | Lets the relay send from one mailbox only. If it is another mailbox now, it says which one and asks before it changes that, also with `-Yes`. The script above runs it. |
| `Azure\Set-TouchdownWebhook.ps1` | Adds, lists, tests or removes a Slack, Teams or email place. Changes the same list as the Alerts tab. `-TenantId` makes it stop at another company. |
| `Azure\Set-TouchdownChecklist.ps1` | Checks the online checklist and uploads it, and keeps the old copy. `-CheckOnly` only checks. `-PolicyFile` uploads a policy document. Also uploads the built-in checklist as `builtin.json`, for the builder to compare with. |
| `Azure\Set-TouchdownAdmin.ps1` | Makes someone an admin of the builder page. For the first one, or when everybody is locked out |
| `Dev\Start-DevBuilder.mjs` | A pretend live app for trying the builder and the live page on your own computer. Run `node Dev\Start-DevBuilder.mjs` and open `http://127.0.0.1:8797/builder`. Everything is made up and kept in memory, and nothing is sent to Teams or Slack. The top of the file lists how to be a viewer and how to see errors |
| `Dev\sample-alerts.json` | The six example messages for the pretend live app, made by the relay's own code from a made-up setup. `Dev\New-AlertSample.ps1` makes it again |
| `Tests\Builder.Tests.ps1` | Tests the builder page's rules, and checks what it makes with the code computers use. Needs PowerShell 7 and Node |
| `Tests\Alerts.Tests.ps1` | Tests the places alerts go to: the Alerts tab, the relay, moving an older list, and that a link never shows. With a pretend storage, Key Vault and Teams. Needs PowerShell 7 |
| `Tests\Azure.Tests.ps1` | Tests the scripts that set up Azure, above all a second run. With a pretend Azure, Entra and Exchange. Needs PowerShell 7 |
| `Azure\Send-TouchdownReport.ps1` | Sends the daily summary of one day to one email place now. `-TenantId` makes it stop at another company |
| `Azure\Get-TouchdownRecord.ps1` | Finds policy records and downloads them. Only reads. |
| `Dev\Show-Window.ps1` | Shows the window with pretend progress |
| `Dev\Start-DevRelay.ps1` | Runs the real relay code on your own computer with a made-up certificate, and keeps data in a folder |
| `Dev\Start-DevSignalR.ps1` | A pretend SignalR for the one above, started with `-LiveUpdates` |
| `Tests\Run-Tests.ps1` | Checks every script for typing mistakes, then runs the client tests in Windows PowerShell 5.1 and the relay, live page and lab tests in PowerShell 7 |
| `Lab\New-TouchdownLab.ps1` | Makes Hyper-V test machines and gets them ready for Autopilot. Stops if signed in to the wrong tenant. |
| `Lab\Start-TouchdownTest.ps1` | Watches the test machines' screens, answers the installer questions and prints PASS or FAIL. It never types a password, pass or PIN. |
| `Lab\New-TestPass.ps1` | Puts a temporary sign-in pass for a test user on the clipboard |
| `Lab\Test-TouchdownReadiness.ps1` | Says whether a version is ready for production. It checks `touchdown.json`, not the test checklist. |

`Lib` holds the helpers these scripts share. The client runs on Windows PowerShell 5.1. The relay and live page run on PowerShell 7.6 in Azure.
