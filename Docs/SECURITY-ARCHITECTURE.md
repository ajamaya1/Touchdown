# Touchdown security architecture

For an IT security review. It describes the code in this repository, and says where a protection is weak or missing. How each part works in detail is in [ARCHITECTURE.md](ARCHITECTURE.md).

| | |
|---|---|
| Version described | 1.8.0 |
| Status | Version 1.3.1 was tested in one real Azure, with a real laptop. What is new since then is tested with made-up data only. Not in production |
| Where it runs | Your own Azure subscription and Microsoft tenant. The people who make Touchdown have no access and receive no data |
| Outside review | No penetration test or outside code review is on record |

Names in `<angle brackets>` differ for each deployment. The *web app* is the app in Azure that serves the four pages: Live, Metrics, Configurator and Digital signage. An *alert place* is a Teams channel, a Slack channel or a list of email addresses that gets alerts.

## 1. Summary for the reviewer

Touchdown shows a checklist to a person on a new Windows computer, and reports the progress to IT. It can also ask the person to accept a policy, and keeps a record of the answer.

**The main protections**

- Computers prove who they are with the certificate Intune gave them. The relay also looks each one up in your Intune. There is no password, key or alert link on a computer.
- The Azure parts sign in to each other with managed identities. Storage keys and SignalR keys are switched off.
- Every application permission in Microsoft Graph is read-only. The relay has `DeviceManagementManagedDevices.Read.All` and `DeviceManagementServiceConfig.Read.All`. The web app has none, unless you turn on looking up apps (`-AppSearch`, off by default): then it has `DeviceManagementApps.Read.All`. See [looking up apps in Intune](#looking-up-apps-in-intune).
- The relay can add policy records, but has no right to change or delete one.
- Every page asks for a Microsoft sign-in. Only when you turn on Digital signage on a TV (`-WallTv`, off by default), three addresses open without one: `/tv`, `/tv-code` and `/tv-data`. They give the status of computers, and only to a TV that an admin gave a code. Names of people are not in it, unless an admin turns them on for that one TV. See [digital signage on a TV](#digital-signage-on-a-tv).
- Only people you add can open the other pages. There are two roles, admin and viewer. The app checks the role itself for every request.
- The web app has its own storage account. In the relay's account it can only read one table and add to one queue.
- The scripts give a person a right on files or secrets only while they work, and take it away. If a script is cut off, such as by closing its window, the right stays until the next script that needs one, 4 hours later or more. Setup's check reports it.

**What to look at first**

1. [Accepted risks and gaps](#9-accepted-risks-and-gaps), mainly the unlocked retention rule, unsigned scripts and missing access logs.
2. [What a policy record proves](#6-what-a-policy-record-proves), and what it does not.
3. [Permissions](#4-identities-and-permissions).
4. A web page can change what every new computer shows. See gap 11.

**Touchdown is a setup record, not a security control.** Do not use a green check to decide whether a computer is safe or may connect. Use Intune compliance for that.

## 2. Data flow and trust boundaries

```mermaid
flowchart LR
    subgraph PC["New computer"]
        W["Window<br/>runs as the person"]
        S["Sender<br/>runs as SYSTEM"]
        W -->|"1. notes in a drop folder"| S
    end
    subgraph AZ["Your Azure subscription"]
        R["Relay<br/>Function app"]
        L["Web app<br/>Function app"]
        ST["Working storage<br/>status and queues"]
        REC["Records storage<br/>checklist, people, alert places<br/>and policy records"]
        KV["Key Vault"]
        LA["Log Analytics"]
        SR["SignalR<br/>optional"]
        R --> ST
        R --> REC
        KV --> R
        R --> LA
        ST --> L
        REC <--> L
        L -->|"saves alert links"| KV
        R -.-> SR
    end
    S -->|"2. HTTPS and device certificate"| R
    R -->|"checklist"| S
    R -->|"3. is this computer ours?"| INT["Intune, through Graph"]
    L -.->|"7. apps, off by default"| INT
    R -->|"4. alerts"| OUT["Teams, Slack or email"]
    IT["IT staff"] -->|"5. Microsoft sign-in"| L
    SR -.->|"changes only"| IT
```

| Boundary | What is not trusted | What checks it |
|---|---|---|
| 1. Person to SYSTEM | Everything the window writes | People can add files to the drop folder but not list it. The person is taken from the file's owner, not its text. Before the sender reads or deletes anything there, it checks that the folder is not a link and belongs to SYSTEM or Administrators, and holds it open so that nobody can swap it. A link is removed and the folder is made again. In any other doubt nothing is read or deleted. Only files named like a note are touched. Of those, links, files with more than one hard link and files over 16 KB are deleted. When Windows does not say how many names a file has, it waits. Only known event types and checklist items pass |
| 2. Computer to relay | The network and the computer | TLS 1.2 or newer, a client certificate, an issuer check, an Intune lookup, size and type checks, and daily limits |
| 3. Relay to Intune | | Managed identity, read-only |
| 4. Relay to alert places | Text that came from a computer | Cleaned of hidden characters, shortened, and encoded for Teams, Slack or email |
| 5. Browser to the pages | The browser | Microsoft Entra sign-in with assignment required. The pages put data in as text, never as HTML. A content security policy limits where it can connect |
| 6. TV to digital signage | Everything, also headers that say who is signed in | A code that works once, then a cookie of its own. It only opens what an admin chose for that TV, until a day the admin chose |
| 7. Web app to Intune (off by default) | What Intune says about an app: names, pictures, rules | Managed identity, read-only. Names are shown as text. Pictures must be PNG or JPEG and small, never SVG. Rules become one of Touchdown's own checks, or nothing |

A local administrator controls everything on their own computer, so boundary 1 does not hold against them.

## 3. How a computer is checked

Azure requires a client certificate on the relay, but does not check who issued it. The relay does that itself (`Test-TdClientCertificate` and `Resolve-TdCaller` in `Relay\Modules\Touchdown.Relay\Touchdown.Relay.psm1`):

1. The certificate must be in date, meant for client sign-in, and lead to an Intune root certificate you saved during setup. The computer's own list of trusted issuers is not used. With no saved certificates, everyone is refused.
2. The name on it must be an Intune device ID.
3. That device must be in your Intune. **This is the step that keeps other companies' computers out,** because Intune certificates share the same issuer.
4. A failed check gives `403`, with no reason sent back. The reason is in the relay's log. A bad report gives `400`, and so does a policy answer over the daily limit. A report format the relay does not know gives `409`. If Intune cannot be reached, the answer is `503`, never "allowed".

Good to know:

- A lookup is remembered for 10 minutes, so a computer removed from Intune can report for that long. "Not ours" is remembered for 3 minutes.
- Certificate revocation is not checked. The Intune lookup takes its place.
- The sender never follows a redirect, so the certificate and report cannot be sent on to another address. It calls itself `Touchdown` (User-Agent), without a version or a computer name.
- After a report that got no answer, the sender checks every 15 to 20 seconds whether the relay can be reached. It opens a TCP connection to the relay's own address on port 443 and closes it: no certificate, no TLS and no data. It does not use the proxy, so a firewall that only lets a proxy out may log these as blocked. That is harmless. They stop when a report gets through, or when the relay answers.
- `/warm` is the only address of the relay that does not check who issued the certificate or ask Intune. Azure itself asks for it during a start. It takes no input, changes nothing, does its work once and answers OK. The template sets `clientCertExclusionPaths` to empty on every deployment, and Setup's check fails when something is in it.
- **Never turn off "client certificate required" on the relay.** Azure passes the certificate on in a header. Without the setting, a caller could write that header.

**Proven:** which device sent the report. **Not proven:** which person used it, the times, and the results. Those are what the computer says.

## 4. Identities and permissions

### Always on

| Identity | Can | Cannot |
|---|---|---|
| Relay (managed identity) | Graph: read Intune devices, `DeviceManagementManagedDevices.Read.All` | Change anything in Intune or Entra |
| | Graph: read the Intune service settings, `DeviceManagementServiceConfig.Read.All`. Touchdown only uses it for the group tag of Autopilot devices. The permission is wider: it can also read Autopilot profiles, enrollment settings, Apple and Google connection settings and terms and conditions, for the whole company | Change any of it |
| | Azure: the roles in the table below | Change the checklist, the access list or the alert places. Change or delete a policy record. Change a secret. Read the history |
| | Exchange, if email is used: `Application Mail.Send`, limited to one mailbox | Send from any other mailbox |
| Web app (managed identity) | Azure: the roles in the table below | Read the relay's files or queues. Change the status of a setup. Add, change or delete a policy record. Delete a file next to the checklist. Read, list or delete a secret. Anything in Intune, unless the line below is turned on |
| | Only with `-AppSearch`, off by default. Graph: read apps in Intune, `DeviceManagementApps.Read.All`. The permission is wider than what Touchdown uses. See [looking up apps in Intune](#looking-up-apps-in-intune) | Change or install anything. Read computers, people or other settings in Intune |
| Sender on each computer | SYSTEM on that computer | Read anything from Azure except the checklist |
| Window on each computer | What the person can do, without admin rights | Open the logs, the private folder or the certificate's key |

**Every role assignment in Azure, and why it is there.** None is for a person.

| App | Where | Role | Why the code needs it |
|---|---|---|---|
| Relay | `touchdown<suffix>` | Storage Blob Data Owner | Azure Functions keeps its keys and its timer lock there. Microsoft asks for this role |
| Relay | `touchdown<suffix>` | Storage Queue Data Contributor | Puts events and alerts in queues and takes them out |
| Relay | `touchdown<suffix>` | Storage Table Data Contributor | Keeps the status of each setup in `Runs` |
| Relay | `touchdown-config` | Storage Blob Data Reader | Gives the checklist to computers |
| Relay | `touchdown-access` | Storage Blob Data Reader | Reads where alerts go |
| Relay | `policy-records` | Touchdown record writer (own role: read and add) | Saves an answer to a policy. Cannot change or delete one |
| Relay | Key Vault | Key Vault Secrets User | Reads the alert links |
| Relay | Data collection rule | Monitoring Metrics Publisher | Sends history to Log Analytics |
| Relay | Log Analytics workspace | Touchdown place lookup (own role: one action, `workspaces/query/read`) | Turns an internet address into an approximate location. By what Microsoft writes about this action, it cannot read a table. Not tried in a real Azure yet |
| Relay | SignalR, if used | Touchdown send updates (own role) | Tells open pages that something changed |
| Web app | `touchdownlive<suffix>` | Storage Blob Data Owner | Azure Functions keeps its keys and locks there. The only other thing in this account is `touchdown-tv`, the list of TVs. That needed no new right |
| Web app | Table `Runs` only | Storage Table Data Reader | Shows the setups |
| Web app | `touchdown-config` | Touchdown checklist writer (own role: read, add, change) | Publishes the checklist and keeps the older copy. No delete |
| Web app | `touchdown-access` | Touchdown checklist writer | Changes who is an admin and where alerts go. No delete |
| Web app | `policy-records` | Storage Blob Data Reader | Lets an admin open a record |
| Web app | Key Vault | Touchdown alert link writer (own role: one right, `secrets/setSecret`) | Saves a new link. Cannot read one |
| Web app | Queue `touchdown-test` | Storage Queue Data Message Sender | Asks the relay to send a test |
| Web app | SignalR, if used | Touchdown listen tickets (own role) | Lets a page listen for changes |

**Email.** The relay must never get `Mail.Send` in Entra. That permission covers every mailbox, and it adds to the Exchange one instead of being limited by it. `Azure\Set-TouchdownMailbox.ps1` sets up the limited kind with [Exchange role-based access for applications](https://learn.microsoft.com/en-us/Exchange/permissions-exo/application-rbac), and asks Exchange to confirm that this mailbox is allowed and another one is not. If the other one is allowed too, the script fails and says so. It is for the relay's own identity in Azure, so there is no app registration, password or secret. `-Remove` takes the role, the rule and the entry in Exchange away. The mailbox stays.

**Report.** Optional, and only for email places that ask for it. It uses the same mailbox and the same permission. It puts a day, a week or a month of personal data in one email or file: computer names, sign-in names, policy answers with the file names of their records, and device details. An admin can leave out the person, the policy answer and each device detail. What is left out is not in the file, the text or the numbers. With CSV, Excel or PDF the text of the email has no names.

**Who chooses the recipients.** Every Touchdown admin, in the Configurator. An admin can also add an email place there, but only from the mailbox that is used already, once there is one. Touchdown warns when an address is outside the domain of the mailbox, and does not stop it. Limit outside recipients in Exchange if you need that. Each change leaves a line in the log with the ID of the admin, without the addresses.

**Download now.** An admin can download the report. It has the same data that admins see on Live. Nothing is kept on the server. Each download leaves a line in the log: the ID of the admin, the format, how many computers and what was left out. Viewers cannot do it.

**Daily summary.** The older email, for places from before the report. Optional, and only for email places that ask for it. It leaves from the same mailbox with the same permission, so it adds no rights. It puts a whole day in one email: sign-in names, computer names, policy answers with record numbers, and, unless the place is set to no technical details, serial numbers, group tags, models, Windows versions and app errors. The same rows are attached as a CSV file. A reason for declining is never in it. Recipients come only from `alerts.json`, or from the older list in Key Vault. Touchdown does not check that they are inside your company, so every admin, and whoever can change that file, decides who gets it.

**Teams and Slack.** Touchdown has no permission in either. It posts to a webhook link that you make. Anyone who has that link can post to the channel, so it is kept only in Key Vault, one secret for each place. An admin can paste a new link in the Configurator but never see a saved one: the web app can save a secret, not read it. Links are only accepted when they point to Teams workflows or Slack, and the relay checks that again before it posts. The same rules count for links from an older setup. A link is never in an answer, a log line, an error or `alerts.json`. Tests check this, also when Key Vault or Teams fails. The alert "Policy accepted" or "Policy declined" says when the name is not the primary user in Intune.

### Only while an administrator sets it up

| Who | Needs | Keeps afterward |
|---|---|---|
| Person who runs Setup or the deployment | Owner on the resource group, and in Entra Privileged Role Administrator (lets the relay read Intune devices) and Cloud Application Administrator or Application Administrator (the sign-in of the pages). Global Administrator covers both. An update needs Owner on the resource group, and usually no Entra role: only when a right or the sign-in has to be made or repaired. Owner on the subscription only when the group has to be made or an Azure service has to be switched on. Uses the normal Azure sign-in, also for Entra. No approval is added to any app | Access to the pages, as the first admin, and Owner in Azure if the person had that already. Rights on files and secrets are taken away at the end |
| Person who sets up email | Exchange Administrator | Nothing from Touchdown |
| Person who looks up policy records | Storage Blob Data Reader on `policy-records`. Give it only to the people who need it: it shows every record, with any reason for declining | That role, until someone removes it |
| Person who uploads to Intune | An Intune role that can manage apps or scripts | Nothing from Touchdown |

**Rights only while a script works.** Owner in Azure does not open files or secrets. When a script needs one, it gives that person the smallest one that does the work:

| For | Right | Where |
|---|---|---|
| The checklist, the admins and the alert places | Touchdown checklist writer: read and write, not delete | `touchdown-config` or `touchdown-access` |
| Saving an alert link | Touchdown alert link writer: save only | Key Vault |
| Reading an alert link: a test from this computer, Setup's check, and the move of the list from before `alerts.json` | Key Vault Secrets User: read only | Key Vault |
| Looking at what could not be sent | Storage Queue Data Reader | The one queue |
| Sending it again with `-Restore` | Storage Queue Data Contributor | Two queues for each kind: where it waits and where it goes |
| Counting policy records before a removal | Storage Blob Data Reader | `policy-records` |

In a setup that does not have Touchdown's own two roles yet, the first two are Storage Blob Data Contributor and Key Vault Secrets Officer until the end of that script. Setup does this only after a yes. With `-Yes` that is the yes. The assignment says "Touchdown: only while a script runs", and the script removes it at the end, also after an error. If a script was stopped hard, the right stays until the next script that needs one, 4 hours later or more. That script looks for leftovers first, and takes away only assignments with that description in these places. A right that is newer can belong to another script that still runs, so it is left alone. One without a date is left too, and the script says so. Setup's check says so, with the name of the person.

**What scripts leave on that person's computer.** `Output` holds the plan, build log, check and summary of Setup, and `Output\Deployed` the code that was uploaded. They hold no alert links and no secrets. The check does not save names of people.

Approvals that a version before 1.2.0 gave to Microsoft Graph PowerShell stay until someone removes them in Entra.

### The web app and its pages

- The app registration `Touchdown live view` accepts your tenant only and has no secret. The deployment finds it by its client ID once that is known. On a first run it stops when two apps have the name, when the app has a secret or a certificate, or when it has a reply address nobody knows. Otherwise somebody else's app could become the sign-in.
- The deployment and Setup's check report every right in Microsoft Graph that the relay or the web app has beyond the ones Touchdown gives.
- "Assignment required" is switched on, and the deployment turns it back on if it finds it off.
- The code also checks that Azure sign-in is on and that a signed-in person is present. If not, it returns no data.
- Who someone is comes only from the headers Azure adds after sign-in. The object ID in two of them must agree. If Azure sign-in is switched off, the headers are not believed and nobody gets in.
- What they may do comes only from `access.json`, in a container of its own (`touchdown-access`). Without that file nobody gets in. Viewers see setups. Only admins can open policy records, see reasons for declining, change the checklist or change the access list.
- An admin added by address has 7 days to sign in, and the role is then tied to their object ID. Whoever gets that address later has no role. Using an invitation is one line in the log, with the ID of who used it and who invited them. See gap 24.
- The live data is prepared once and shared for 2.5 to 30 seconds, in memory only. While a new copy is made, a page can get the last one, which is at most about 2 minutes old. Admins and viewers each have their own copy, and the role is checked for every request before either is used. So somebody who is taken off the list does not get the last copy either, from the moment that check sees the change. The access list and the list of TVs are never given out old this way. The mark a page sends to get only what changed (`since`) gives no rights: the list it is compared with is always the one of the role that was just checked, and anything unknown in it gets the whole list of that role. Logs and policy records are never shared this way.
- Pre-provisioned computers that wait for their person stay on Live for up to 365 days, also when they were last heard from more than 7 days ago. They have no person yet. The list of them is shared for 60 seconds, in memory only, by Live and Digital signage. Each answer is still made for the role that asks.
- The setups from 7 to 30 days ago are shared for 60 seconds, in memory only. Admins and viewers each have their own copy here too. Logs are not in it.
- Metrics has the same sign-in and access list as Live. The list is checked for every request, also when an answer is ready, so somebody who was taken off it gets nothing. Both roles see the same numbers. They are kept in memory only. A visit can get numbers that are up to 72 hours old, with their age, and newer ones a moment later. So a setup that was deleted can still be counted until then. Its data has no names of people or computers, no serial numbers and no device or setup IDs. It has the day, the site, the make and model, times in minutes, the highest network speed during setup, the policy answer, and the names of apps and issues, one line for each setup.
- That is not the same as anonymous. In a small company, a rare model on a quiet day can point to one person. Everyone who can open the page can already see that person on Live.
- **Digital signage shows computers and no person,** and is held to that three times. What the wall may have of a setup is picked out when the list in memory is made (`ConvertTo-TdWallFact`). The relay writes each answer field by field from a list of allowed fields (`Get-TdWallBoard`), so something new on a setup never gets there by itself. And the page reads only those fields by name. A line has: computer name or serial number, site, status, stage, percent, minutes, since when, and whether it finished with problems. No model, location, app name, log line or policy text is in it. A name with an @ is replaced by the serial number, and so is one with the user name or the email name of that setup in it, or a part of that name, with or without accents. A site is named by its group tag, and only when 3 or more of the counted computers have that tag: those of the last 7 days, and pre-provisioned ones that wait longer. The exception is a screen or a TV for one site: it always shows that site, also with one computer. A tag with an @ or a comma in it is never shown. What is left is trust in the group tag and the computer name: that text is on the screen. Touchdown cannot see that a nickname or initials are a person, and has nothing to compare while no user is known. So serial numbers is the first choice for a TV. Take computer names only when they never say who uses them. `/wall` needs the same sign-in as the other pages. Only there a declined policy is called that, and a button shows the user names, off every time the page opens. So whoever has the keyboard of that screen can open Live too. For a screen in a room, use a code instead.
  The relay takes out a tag with an @ or a comma itself, so it is not in the answer either.
- Names of apps, models and sites come from computers. The pages put them in as text, never as HTML.
- The live data has the Intune device ID of each computer, so the page can tell that a computer was set up again. Viewers and instant updates get it too.
- The code also compares the tenant of a sign-in with the tenant of the app, in case somebody opens the sign-in to other companies by mistake. A different tenant is refused, with a warning in the log. The app reads its own tenant from its storage token, so this needs no setting and no permission. When one of the two is not known, this check is skipped, the other rules still count, and the log says so once for each process. *Not tried in a real Azure.*
- For a person, the server refuses an object ID that was not on the list before and is not the one of the admin who saves. New people come in by address. So a made-up ID cannot count as the last admin. An admin whose account was deleted in Entra still counts, because Touchdown has no right to look accounts up. The Configurator reminds an admin of that when they take away their own role.
- When a group has the admin role, its owners decide who is an admin. The Configurator says so, and the log line of such an admin ends with "admin through group" and the group's ID. Use a group only a few people can change, or add people by name.
- A person's own line wins over their groups. Otherwise the highest role of their groups counts.
- If the access list cannot be read, nobody gets in. Someone who is taken off the list loses the open page too: at the next request it closes the instant connection, removes everything from the screen and stops asking.
- The app registration has `groupMembershipClaims` set to `ApplicationGroup`. A sign-in then only names groups assigned directly to this app, and only for direct members. *Not proven here.*
- A change needs a JSON request, a header only our own page adds, and this site as its origin. Another website cannot make an admin's browser send all three.
- Each publish, access change, alert change and opened policy record writes a line with the time, the object ID, what it was and the result. The line for a role or alert change says what was added, removed or changed, by ID and kind. It never has a name, an address or a link.
- The pages share one script and one style sheet (`LiveView\Shared`), pasted in by the server. A page loads nothing from other sites. The content security policy starts from `default-src 'none'` and lets a page connect only to its own site, and to SignalR when instant updates are on. Text is put in as text. A test checks that the Configurator has no way to turn text into HTML. Links that are not `https` or part of the site are dropped, and files made for Excel are safe from formulas.
- The browser may keep a page itself, because there is no name and no data in it: Live, Metrics and Digital signage for 5 minutes (`private, max-age=300`), and after that only when the server says it is still the same. `private` means that nothing in between, such as a proxy, may keep it. The Configurator and the page with the TVs are never kept (`no-store`). The server checks who is asking first, also before it says "still the same". Everything with data, and every refusal, is `no-store`. So somebody who was taken off the list can see an empty page for up to 5 minutes, but no data.
- One word about who is signed in is kept in the browser: the last known role, `admin` or `viewer`, for that tab only (`td.role` in `sessionStorage`). No name or address. It only decides which links a page shows before `/api/me` has answered. Changing it by hand shows a link and nothing behind it, because the server checks the role for every request. It is cleared by **Sign out**, and when the server says that the sign-in ended or that the person is not on the list.
- The list of computers is only in the memory of the open tab. No computer name, person or serial number is written to the browser's storage. When somebody leaves any page, also by signing out, it is emptied before the browser can keep it for the Back button, and Back asks the server again.
- The pages hide what a viewer may not open. That is only to keep them tidy. The server checks the role for every request.
- Changes that are not published are kept in the admin's browser (local storage): the checklist with its links, wording and pictures. No list of people, no alert places, no webhook links and no sign-in details. They are offered again for 60 days. On a shared computer, publish or discard the changes before signing out.
- An alert link that an admin pastes in the Configurator is only in a hidden box and in the one request that saves it. It is not in local storage, the address, the list of changes, a message on the page or the browser's console. The box is emptied after saving, canceling or leaving the section. It is not a password box, so browsers do not offer to keep the link. The Show button shows it on that screen until then.
- Multifactor sign-in is not enforced by Touchdown. Use Conditional Access.

### Looking up apps in Intune

**Off by default.** Setup asks about it, and `-AppSearch` turns it on. Admins can then pick apps in the Configurator, so they do not have to type them in. Everything else in Touchdown works without it.

**The right.** The identity of the web app gets `DeviceManagementApps.Read.All`, and nothing else. It cannot change or install anything. Setup gives it only to that identity, sees when it is there already, and takes it away when you turn this off. Giving and taking needs Privileged Role Administrator or Global Administrator. Azure can keep an older answer for up to a day, both ways.

**What that right also opens.** Microsoft has no smaller one. It reads every app with its settings and install commands, app configurations, app protection policies, which groups get an app, and on which computers and for whom it is installed, for the whole company. Install commands and scripts sometimes have a password or a license key in them. Somebody who breaks into the web app could read all of that. Before you turn this on, take secrets out of install commands.

**What Touchdown does with it.** It reads the Windows apps, and for an app that an admin picks also its detection rules and whether it is required for anyone. To the page go only the name, publisher, type, picture, assigned or not, required or not, and the check. Scripts, install commands and groups never leave the server, and are not in the log. A registry value that a rule compares with is part of the check: after publishing it is on every new computer. If it looks like a license key, the page shows it and the admin has to agree.

The log has a line for each new look at the list and for each app that is looked up: when, the object ID of the admin, and the ID of the app.

**Who sees it.** Every admin of the Configurator sees the names of all Windows apps, also somebody who may not see them in Intune. Scope tags do not count here. Viewers see nothing of it: the server checks the role again for each question.

**Limits.** The address takes only requests from Touchdown's own page. Pages, size and time are limited, and a request to wait from Intune is respected. The list is kept in memory for 5 minutes and is not saved.

### The upload address of both apps

Azure gives each app a second address for uploading code: `touchdown-relay-<suffix>.scm.azurewebsites.net` and `touchdown-live-<suffix>.scm.azurewebsites.net`. Both can be reached from the internet. They want a Microsoft sign-in with an Azure role on the app, such as Owner. User names and passwords for uploading are off, also for FTP. The deployment sends the code there over HTTPS.

### Digital signage on a TV

**Off by default,** for new installations and updates. It opens only with `-WallTv` or a yes in Setup, and an update keeps what was chosen. After a deployment the script checks from outside that nothing else is open. If that is not certain, it switches this off again by itself.

A TV has no Microsoft sign-in. An admin makes an 8-digit code, and the TV trades it for a cookie. Azure's sign-in lets exactly three addresses through (`excludedPaths` in `azuredeploy.json`):

| Address | Without a code | With a good code or cookie |
|---|---|---|
| `GET /tv` | The page, with no data in it. The same for everybody | The same |
| `POST /tv-code` | `That code does not work`, or `Too many codes were tried` | `ok`, and the cookie |
| `GET /tv-data` | 401, without data | What the admin chose for this TV: computers with their names or serial numbers, or only totals, for all sites or one, with or without the names of sites. User names only when an admin turned them on for this TV |

- **The code.** Drawn by a cryptographic random generator. It works once, for 24 hours because it is sent to somebody, or for 1 hour if the admin chooses that. At most 5 wait. It is never in an address, a log line or an error. Wrong, used and run out get the same answer, with the same amount of work.
- **How it is kept.** As an HMAC with a random key of its own, next to that key. That keeps it unreadable at a glance and in a copy. It does not protect it from somebody who can read `touchdown-tv`: 100 million possibilities are tried in seconds. What protects it there is who may read that container, and the 24 hours.
- **Guessing.** 5 tries an hour for one internet address and 20 an hour for everybody together, counted in storage before the code is looked at. If they cannot be counted, no code is taken. The count belongs to a clock hour and only goes forward: a request that arrives late never starts it again. The address is the one Azure adds last, never one the caller wrote. So at most 20 tries fit in a clock hour, 40 in the minutes around the change of an hour, and 500 in the 24 hours that a code works, because those touch 25 clock hours. So the chance that somebody guesses one is 1 in 200,000 with one code waiting, and 1 in 40,000 with five. If somebody tried all day for a whole year with five codes always waiting, it would be a little under 1 in 100. The prize is what that TV shows. The log says when a limit is reached, and the alert places that get "Setup failed" get one alert, at most once a day. That alert has fixed words. The downside: a stranger can use up the 20 tries, and then nobody can add a TV in that hour.
- **The cookie.** 256 random bits, `__Host-`, `Secure`, `HttpOnly`, `SameSite=Strict`. Only its SHA-256 is kept. It is worth nothing after the end of the access, or 90 days after it was last used. Revoking the access of a TV works within about 45 seconds, also while the page for TVs is off.
- **The end of the access.** The admin chooses 1, 7, 30, 90 or 365 days. 30 is chosen at first. The time is kept on the server and looked at with every request, so nothing on the TV can make it longer. An end that cannot be read counts as over. An admin can extend or shorten it, and that is an AUDIT line. Each extension counts from that day and can be repeated, so 365 days is the most for one extension. There is no maximum for all of them together.
- **Names of people.** Off for every TV until an admin turns them on for that one (`POST /api/wall-tvs/people`, admins only). Anybody who can see the screen, or who has the cookie of that TV, can then read who gets which computer. Keep it off where visitors come. Only the user name goes out, never an email address. In many companies that is the first part of the address. Off, the server leaves the names out of the answer. Hiding them is never left to the page. Turning it off works within about 20 seconds, when the TV asks again. When the list of TVs cannot be read, the names stay out. A TV that gets no answer takes the names off the screen after 3 minutes. Each change is an AUDIT line with who, when, which TV, and on or off. Choosing to show no computers on a TV turns them off too.
- **Playlists and groups never show more.** What a TV may say (its site, how computers are called, names of sites and of people) stands on that TV. A playlist, a group or a widget cannot carry any of it: the server takes only known fields, and the site of the TV always wins. What is missing, damaged or unknown becomes the four counters, also for a display whose group is gone. A widget for a site that no computer has is empty, and that word is not in the answer. The server sends each widget only its own data, so a TV with totals gets no computer at all, and that is never left to the page. Tests check both.
- **The small pictures on the page of an admin** come from the same answers the TVs get, and only admins get them. Names of people are left out on the server, also for a TV that shows them.
- **Answers to the policy** are one widget: how many accepted, declined and did not answer yet, never for fewer than 3, and never whose. With few computers, a number that goes up can still point at somebody. So it is off for every TV, and an admin turns it on for that one TV, after a question. Without that the four counters are in its place. Turning it off works like names of people: at the next question of the TV, also on another server. *Most common problems* leaves out everything about the policy.
- **Never on a display:** who declined, records and their numbers, email addresses, internet addresses, an approximate place, the text of a log or an error, why an app failed, which computer has no protection, codes, and links with a secret. There is no widget for them.
- **A message** is plain text an admin typed, 200 characters at most. The page puts it on the screen as text, so a tag or a script in it is only letters.
- **Changes in the library** (`POST /api/wall-library`) and on a display (`POST /api/wall-tvs/change`) are for admins only, with the role read anew from storage, the check against forged requests, and an AUDIT line for each one. A change of a playlist reaches a TV only with Publish. Revoking a TV and turning names of people off never wait for that.
- **What a TV never gets:** an email address, a policy answer, a line of a log, a location, or a group tag with an @ or a comma. Until a setup is finished, the answer is worked out as if nobody had answered the policy, so the line, the counters, the order and the sentence are the same, also after the computer went silent. After that the status can hint at it: where the policy must be answered, "Finished" means it was accepted, and "Finished with problems" can mean that an accepted answer is missing. A test compares the whole answer, from 1 minute to 30 hours. What a TV shows stands on its entry on the server. Nothing the TV sends can change it. A test fills every column of a setup with private values and looks for them in the answer, in every state.
- **TVs from before these choices** keep what they had: the totals, their setting for names of sites, and one year. An update never shows more. A test compares the answer word for word. Only near the end of the access, the time of that end is added. Those totals count a declined policy under needs attention, as they did before, without saying which computer.
- **A TV for one site** always shows that site and its computers, also when there is only one. An admin chooses it from the group tags the server knows. No other text is taken.
- **Going back to version 1.3.1 or older.** Remove the TVs first, or use `-WallTv:$false`. The older one ignores the end date, and lets each TV in for a year from the day it was added.
- **It can never become a person.** These three never read the headers that say who is signed in, and never use the access list. They have code of their own. A test follows every function they can reach. The cookie opens no other address.
- **Redirects.** `/board`, `/` and `/settings` ask for the sign-in like every page, and only ever go to `/live` or `/builder` on the same site. What came after the `?` is written anew, so a made-up link cannot lead to another site.
- **An own name** (`-CustomDomain`) needs a TXT record that proves the name is yours, so nobody else can add it to their app in Azure. The script warns when neither Azure nor the DNS servers of the computer that runs it have that record. When you stop using it, delete the CNAME: one that points at nothing can be taken over.
- **Changes and an own name.** A change is only taken when it comes from a page of this app: from Azure's name of it, or from the company's own name in the setting `TOUCHDOWN_LIVE_HOST`.
- **No other address begins with `/tv`.** Microsoft does not write down how it compares these paths: whole, or only the beginning. A test fails when a new page would be opened too. Setup's check tries the closed pages from outside, with a made-up sign-in and with tricks such as `/tv/../live`.
- **What a copied cookie gives:** what that TV shows, until its access ends or an admin removes it. It is not tied to one device. A copied link gives nothing: without the cookie it asks for a code.
- **When storage has a problem,** the answer is 503 and no data. The cookie stays, so the TV comes back by itself. A missing list of TVs counts as a problem, not as "not added".
- **The page cannot switch it on.** `/wall-tvs` only says how. That needs somebody who may change the web app in Azure, so the sign-in of a Touchdown admin alone never opens an address. The tab of an admin leads to that page and the tab of a viewer to the board. That is only a link: the server checks the role for the page, the list and every change.
- **Off:** `-WallTv:$false`. The three addresses then ask for a sign-in like all others, and answer 404 after it.

## 5. Data

### What is collected

| Kind | Examples |
|---|---|
| About the person | Sign-in name, email address, policy answer, reason for declining (optional, unless the checklist sets a minimum length) |
| About the computer | Name, serial number, make, model, Windows version, group tag, security state such as BitLocker and Secure Boot, memory, disk, network adapters, DNS servers, power |
| About the setup | Installed programs, app and script results, errors, whether OneDrive is signed in, backing up and syncing, health readings, times, when each part of the setup began and ended, install time for each app |

**What Windows says about pre-provisioning.** Touchdown reads events 62406 and 62407 in the Windows log `Microsoft-Windows-Shell-Core/Operational`. It uses only the names in a fixed list, and from the value only the message, the error code, the result, the time it took, and the part and step of the setup screen. One name holds how many items were installed, and those two numbers are used too. **The value itself is never sent:** in one of these events it holds the IDs that Autopilot uses for the computer. IDs and email addresses in a message become `***`. The names for a failed pre-provisioning are confirmed on a real computer for one case: device setup ran out of time at the apps.

The relay believes these lines by a mark that only the SYSTEM part of Touchdown adds. It is taken out of every note from the person's window, and the relay stops looking at the marks once somebody is at the desktop.

**Warnings and errors from Windows.** Touchdown sends every warning, error and critical event about Autopilot, device management, Microsoft Entra sign-in and device registration. [Which logs](ARCHITECTURE.md#47-the-sender). These can name people, so the text is cleaned on the computer first, for the line and for `raw`:

- **Becomes `***`:** email addresses, account names (also as `DOMAIN\name`) and IDs, VPN names, profile folders (also on a share, and however the slashes are written), the company behind "OneDrive - ", the computer's own domain and the names of the people who sign in to it wherever they stand, the company's name, domain and ID, passwords and tokens, what a setting is set to, the values in an install command, display names and names in a certificate (`CN=`), and every web address. Of an address at Microsoft the server name stays.
- **Stays:** error codes, HRESULT, HTTP status, the server's error code, the MS-CV, and the correlation, request or activity ID. Such an ID names one request, not a person or a computer. Microsoft finds its own log of the request with it, so without it a support case cannot go on. Every other ID in these logs becomes `***`.
- **Device registration and Windows Hello:** only the first line and lines on a fixed list, because the others hold the person, the company and keys.
- **Windows in another language:** names stand behind English labels. So for sign-in, device management, registration and Hello, no text is sent then, only the codes.
- **Intune's own logs** (`raw` only): IDs of apps and scripts stay. The ID of a person becomes `***`.
- **What a setting is set to** can be anything, like the key of a Wi-Fi network. So everything from its label up to the result goes, and when the label is not known, all but the start of the sentence and the error code. The separate values of such an event are not looked at.
- **The setup screens:** never the whole value, only the name of the event and the parts named above.

Cleaning like this lowers the risk, but cannot promise to catch every name.

**Facts about the computer that are sent too:** last start, memory and disk kind, maker and version of the security chip, state of the 2023 Secure Boot certificates, names and link speed of real network adapters, DNS servers, whether the system account uses a proxy, power and battery, the Windows Hello for Business policy and whose it is, the settings of the setup screen, parts of the Autopilot profile, and whether a restart is waiting. Virtual adapters are left out, because their name can show which VPN is used. IPv4 addresses of DNS servers are sent, because they help support. They can show the region, the internet provider or a part of the internal network. IPv6 addresses of DNS servers are only counted, because at home they can show whose connection it is. The address of a proxy, the template for computer names and the company are never in these lines.

**Left out on purpose:** what scripts print, values in install commands, Wi-Fi and VPN names, and names of local accounts. Values in install commands become `***`. Other log lines go through a filter for passwords, keys and tokens (`Hide-TdSecret`): `name=value` in many forms, sign-in tokens, XML and JSON fields, product keys, recovery keys, private keys, and sentences like "password is ...". The same filter is used for the original text (`raw`), for lines about Touchdown itself, and for reasons in the logs on the computer. The relay has no filter of its own. A filter like this lowers the risk, but cannot promise to catch every secret.

**What the log itself said (`raw`).** A log line can also carry the name of the log, who wrote it, its number, level, record number and time, and up to 1,000 characters of its text, for a case with Microsoft support. The relay cleans and shortens it, and drops it from a policy answer. Whoever may see the log of a setup on Live, admins and viewers, sees this too. It is only in the table `Runs`, for as long as the log line (see below), or shorter: when a log gets too big, this part goes first, from the oldest ordinary lines on. Errors and a failed pre-provisioning keep it longest. It is not in Log Analytics, alerts, the daily summary, its CSV file or instant updates.

The computer itself does not send its location or internet address. The relay does see the address a report comes from. It uses it once to look up an approximate location, and keeps only the location.

### The approximate location

- It can be a city. For someone who sets up a computer at home, that is the area they live in. Together with their name this is personal data. Mention it to staff, and check if your works council or privacy team has to agree.
- Admins and viewers both see it on Live. It is not on Digital signage.
- It is a guess from MaxMind GeoLite2 data, through Microsoft. A VPN, a mobile network or a proxy shows another location. Do not use it to prove where somebody was.
- Touchdown never saves the internet address, and never writes it in a log line, an error or an answer. The relay remembers it in memory for up to 12 hours, so an office is looked up only once.
- **One place outside Touchdown:** if an admin turned on query auditing for the workspace (table `LAQueryLogs`), Azure writes down each query, and the address is in it. Azure's own web server logs, if somebody turns them on for the relay, have it too.
- Off for the whole company: `-ImagedAt:$false`, which sets `TOUCHDOWN_LOCATION` to `off`. Locations that were saved before stay until their setups are removed (30 days without a report, unless you changed that).

### Where it is and for how long

| Place | Holds | Kept |
|---|---|---|
| Working storage, table `Runs` | Status, recent log lines with when the relay got them and what the log itself said (`raw`), a few times and app results for Metrics, how far Autopilot pre-provisioning is (when it began, was done or failed and why, when Reseal was pressed), and how long the computer was off after it | 30 days after the last report. Unfinished setups: 365 days, also when only the policy is still open or declined. When the same computer was set up again, the older unfinished one also goes after 30 days |
| Working storage, queues | Items on their way | Until handled. An alert waits up to 6 days when Teams, Slack or email is down. Items that failed 8 times: up to 7 days |
| Records storage, `policy-records` | One data file and one printable page for each answer, and policy documents | Protected for 365 days by default. **Nothing deletes them after that** |
| Records storage, `touchdown-config` | The checklist and older copies (with the object ID of who published), the built-in checklist and uploaded policy documents | Until you delete them |
| Records storage, `touchdown-access` | The access list with work addresses and object IDs, the alert places with email addresses (no links), and a copy from before each change with the object ID of who made it | Until you delete them. After an update from before 1.2.0, a dated copy of each old list stays in `history/` of `touchdown-config`. Nothing reads it |
| Web app storage, `touchdownlive<suffix>` | What Azure Functions needs to run. No setups and no records | |
| Web app storage, `touchdown-tv` | The TVs and the codes that wait: name, site, what it shows, the object ID of who added it, when, when its access ends, last seen, and fingerprints of the code and the cookie. How many codes were tried this hour, with a short keyed fingerprint of each internet address, and the day of the last alert about that | A code 1 or 24 hours, a TV until its access ends, 1 to 365 days, or 90 days after it was last used, and then until the next change. The tries: until the first try in a later hour |
| Log Analytics, `TouchdownEvents_CL` | Every event | 365 days by default |
| Log Analytics, app logs | The apps' own messages, with computer names and device IDs | 30 days |
| Key Vault | Alert links, and in older setups the list with email addresses for alerts | Until changed. Earlier versions of a secret stay readable for people who may read secrets. Deleted secrets can be restored for 30 days |
| The computer, `C:\ProgramData\Touchdown\Logs` | The local logs | Stay on the computer. Only SYSTEM and administrators can open them |
| Teams, Slack or email | The alerts. They name the computer and the person, and, unless the place is set to no technical details, the model, serial number and group tag | Your own rules there |
| The alert mailbox and the mailboxes of the recipients | The report or the daily summary, with its file. A copy stays in Sent Items | Your own rules there. Touchdown never deletes one |

Deleted or replaced files in the records storage account can be brought back: older versions stay, and deleted files stay 30 days.

Storage, history and secrets are in the Azure region you pick. Teams, Slack and email keep alerts where they keep everything else.

### Stronger protection for policy records

Two things are off by default. Setup's check mentions it.

- **A delete lock** on the container `policy-records`: `-RecordsLock`. Nobody can delete the container, also not an Owner by accident, until the lock is taken away with `-RecordsLock:$false` or in the portal. Touchdown cannot be removed while it is there. It does not protect single files, because the retention rule does that. It is not on the whole storage account: a lock there would also stop the scripts from taking their temporary rights away.
- **Locking the retention rule.** After that nobody can shorten or remove it, also not an Owner. **It cannot be undone,** and the storage account cannot be deleted until the last record is old enough. So no script does it. Decide the number of days first, then do it by hand: Azure portal, `touchdownrec<suffix>`, Containers, `policy-records`, Access policy, Lock policy.

### Encryption

- **On the way:** HTTPS only, with TLS 1.2 or newer.
- **Stored in Azure:** Azure's standard encryption with Microsoft's keys. Your own keys are not set up.
- **On the computer:** not encrypted by Touchdown. That is left to BitLocker.

## 6. What a policy record proves

Each answer makes a data file and a page for printing. The page sorts every fact by who says so:

| Part | Source | How sure |
|---|---|---|
| Which computer, which certificate, when it arrived | The relay | Checked by the relay |
| Computer name, serial number and primary user | Intune | As sure as Intune is |
| Policy text or document | The relay's own copy, matched by SHA-256 fingerprint | Strong when it says "matched". The record says so when it could not be matched |
| Who answered, what they clicked, and the time on the computer | The computer | A claim |

- The record compares the person's name with Intune's primary user, and says whether they match.
- It also says how far off the computer's clock was.
- It says when SYSTEM on the computer picked the answer up (`policy.collectedUtc`). The record page calls it "Received by the computer's own service". The person cannot set that time without admin rights, but it comes from the same clock.
- A record is made once. A repeated delivery finds the first one, and nothing is overwritten.
- **A local administrator could fake an answer from their own computer.** So could someone using an unlocked computer that is signed in as another person.
- Records are not digitally signed. Their protection is the storage rule and the relay's limited rights.
- **An answer is kept in three steps, and a step only lets go when the next one has it.** The window keeps it in the person's own progress file. The sender's note is written to the disk before the window lets go. The sender saves it in its queue before it removes the note. The same answer can come more than once after a crash. The sender knows it by the time of the decision, so it is recorded once. If the window can neither hand over nor save an answer, it writes event 1004, and the person is asked again at the next sign-in.
- A person can change their own progress file, so an answer proves what was sent from their account, not more than that.

Whether this is enough as legal evidence is a question for a lawyer.

## 7. Protection on the computer

- The installer makes its folders together with their permissions. A folder that someone planted is moved aside, and a link is removed.
- The private folder, logs and program files cannot be changed by people without admin rights.
- Progress is kept twice, in the same folder with the same permissions. If both copies are damaged, the setup is put together again from the audit log, which only SYSTEM and administrators can open. The log says whose setup it was, by account ID (SID). A report that waits and is damaged is made again from it too, also a policy answer, but without the reason for declining: that reason is never in a log. A setup from before a reset by IT is not brought back, and a note from before it brings nothing back.
- An online checklist has less power than the built-in one. It cannot add a program to open, a scheduled task or a check script, and it cannot change the relay address. It cannot turn on `mustAnswer` or `signOutOnDecline` when they are off in the built-in one. The built-in one can list the only sites its links may go to (`linkSites`). SYSTEM checks it before use, and the window checks it again. One bad line refuses the whole checklist.
- An installer whose scripts are signed by a publisher the computer does not trust stops before it changes anything, so an older Touchdown keeps working.
- An online checklist can carry three pictures (two logos and an icon). Only PNG written as text is taken, never a web address or a file path, so showing one makes no connection. The server, Setup and `Set-TouchdownChecklist.ps1` also check that the first 8 bytes are those of a PNG before they publish. The window checks the length (40,000 characters), the kind and the size (1000 pixels a side) before it unpacks a picture. It does this as the signed-in person, not as SYSTEM. A picture that fails is left out.
- An online checklist can change the wording of buttons and headings, but not the warning that declining signs the person out and loses unsaved work. The log and the policy record do not use the changed button words.
- After the first person is done, everything but the logs and a small registry note is removed. When something was still open, that waits until it is right, or until the computer was on for 24 more hours. In that time the sender still runs as SYSTEM, the window does not start, and nobody can send such a line through the drop folder. To see whether an app is there or a program is open, the sender reads the person's own part of the registry and asks Windows who owns the program. It only sends whether the item is done.
- About LAPS the sender only says whether the settings are there, where the password is set to go, whether saving it worked, and the error code when something failed. It never reads the password, and it leaves out the name of the account, also in the details.
- Tidying up, installing and uninstalling never run at the same moment. One waits for the other, 2 minutes at most.
- Cleaning up and uninstalling delete only a folder that belongs to SYSTEM or Administrators, and never go through a link: of a link only the link goes. The drop folder is closed to people first, and in it only files named like a note are deleted. What is left is named in the output.
- For the OneDrive step the window reads, as the person: OneDrive's work account in their registry, where Windows keeps Desktop, Documents and Pictures, and the sync state of those folders. It opens no files and changes nothing. Only the outcome is logged, such as "Your Pictures folder is not backed up yet", never a path, file name or account. An online checklist can only switch the folder part (`backup`) on or off.
- If the policy is set to sign people out when they decline, Windows closes their programs without asking. Unsaved work is lost. The window warns them first.

## 8. Threats and what stops them

| Threat | Protection | What is left |
|---|---|---|
| A stranger sends fake reports | Certificate, issuer check, Intune lookup | None known, as long as the client certificate setting stays on |
| A person without admin rights fakes their own progress | None. The checks run as them | They can fool the checklist, not another person's setup |
| A person writes a note as someone else | The file's owner decides who it is | Local administrators can |
| A stolen device certificate | Only SYSTEM and administrators can use the key. Removing the computer from Intune stops it within about 10 minutes | Until it is removed, it can report as that computer |
| A computer makes up its address to appear somewhere else | Only the last entry of `X-Forwarded-For` counts, and Azure should write that one. Not tried in a real Azure yet | A VPN shows another location |
| Text in that header changes the query | It has to be an internet address, and is written out again before it goes into the query | |
| A computer chooses its own site | The group tag comes from Intune, not from the computer | Someone with admin rights on it could copy another serial number. The site is information, not a security control |
| A flood from one computer | Each day: 5,000 events, 200 saved setups, 30 alerts, 25 policy records, and 3,000 reports with nothing new. A body over 180 KB is refused by its length before it is read | Many computers at once could still fill the small server. There is no firewall or flood protection in front of it |
| Harmful text in a name or log line | Cleaned by the relay, encoded in pages and alerts | |
| Someone changes the checklist | Only admins on the access list, and people with a write role on `touchdown-config`. Computers refuse new programs, tasks and scripts. The one before is kept | An admin account that is taken over can change wording, button texts, pictures, links and the policy on every new computer. For example, it could swap the words on Accept and Decline. The record keeps what was really chosen, not the button text. It cannot make people answer, or sign them out, unless the built-in checklist does. See gap 11 |
| A stranger guesses the code of a TV | 20 tries an hour for everybody together, and codes that end | See [the numbers](#digital-signage-on-a-tv). They can use up the tries, so no new TV can be added until the next hour. TVs that are on keep working |
| A stranger writes the sign-in headers themselves | The addresses for TVs never read them. On all others Azure's sign-in stands in front | That Azure keeps them out on every path is tried by Setup's check. Not tried in a real Azure yet |
| A stranger floods the addresses for TVs | They cost little: the page has no data, and made-up cookies are refused from memory | The web app shares its small server with the relay, and there is no flood protection. It is off by default, and `-WallTv:$false` puts the sign-in in front again. See gap 27 |
| A code or a TV ends up with the wrong person | Each TV is on a list with who added it and when. Remove it there | They see what that TV shows until then, or until its access ends. Choose a short time, or counters only, where visitors can see it |
| Another website makes an admin's browser publish something | Origin, a special header and the content type are all checked | Harmful code inside our own page would get past this |
| Someone puts code in a name, a text or a problem message | It is always shown as text. Tests check this | A mistake in the page itself |
| Someone makes themselves an admin | Only an admin can change the list. The deployment never overwrites one | Anyone who can write in `touchdown-access` can change it, such as an Azure owner who gives themselves that role. That is also the way back in. Somebody who may only publish checklists cannot, once the update to 1.2.0 has finished moving the list |
| An old work address goes to a new person | The object ID is filled in at the first sign-in, and only that ID counts from then on | An admin invitation works for 7 days. See gap 24. A viewer line with only an address stays open until it is used |
| Harmful text in a CSV or Excel file | Text that looks like a formula gets a `'` in front, at the start of a cell and after a semicolon, a tab or a new line inside it, so Excel does not run it. Full-width signs count too. The files from Live have the same rule. In the Excel file every name is stored as text, and there is no formula in it | |
| The report or the daily summary goes to the wrong people | Only admins and people who can write in `touchdown-access` can change the recipients. Each change leaves a line in the log. A place can leave out technical details | An email can be forwarded, and cannot be taken back. See gaps 17 and 18 |
| The relay stops while it sends an alert | The queue keeps the alert and gives it out again after 10 minutes. It then says when it happened | It can come after a newer alert of the same computer. If it had just left, it comes twice |
| A report or daily summary is sent twice, or never | The day is claimed before it is sent. Failures are tried again for a little over 2 hours, then logged | When nobody can tell whether it left, it is not sent again |
| Someone uses "send now" for the daily summary | It goes through Azure's own management, and needs Contributor or higher on the relay. It only sends to a place that is already set up | It leaves a line in the history |
| Someone changes a policy record | The relay cannot. A retention rule blocks changes and deletion | The rule is unlocked. See gap 1 |
| The web app is broken into | It cannot read an alert link, change the status of a setup, reach the relay's files, or change records | It can read all records, and replace the online checklist, its older copies, `builtin.json`, the access list and the alert places (`touchdown-config` and `touchdown-access`). Older versions of these files stay for the Azure owner to bring back. It can write over any secret in the vault (gap 19). So it can stop alerts or send them somewhere else. Computers still refuse what their own built-in checklist does not allow |
| Someone uses the test button to flood a channel or send their own words | The text is fixed. One a minute for each place, 10 an hour in all | The count is in memory, so it starts again when the app restarts |
| Someone saves a link that points inside your network or to another site | Only Teams workflow and Slack addresses are accepted, checked twice, and a redirect is not followed. Links from an older setup are checked too | Those services are open to everyone. See gap 18 |
| The relay is broken into | It cannot change Intune, change records or send from other mailboxes | It can read device details and alert links, fake status, and add false records |
| A harmful Touchdown release | Scripts can be signed, also the platform script, and then Windows refuses changed files | Signing is not required. See gap 2. A computer with App Control for Business (WDAC) needs signed scripts and a publisher rule for that certificate. That is not tested. Intune only checks the platform script's own signature when "Enforce script signature check" is on |

## 9. Accepted risks and gaps

These are true of the code today. **Open** means that something can still be done. **Partly** means that a part is fixed. **By design** means that it is a choice, with the reason. **Fixed** ones stay in the list so that the numbers do not change.

| # | State | Gap | Effect | What to do |
|---|---|---|---|---|
| 1 | Open | The retention rule on policy records is **unlocked**. The deployment never locks it, and leaves a locked one alone | Someone with enough rights in Azure can shorten or remove it, then delete records | Decide the number of days, then lock it. **Locking cannot be undone.** `-RecordsLock` adds a delete lock. See [stronger protection](#stronger-protection-for-policy-records) |
| 2 | Open | Scripts are only signed when you build with `-CertificateThumbprint`. The script Setup makes is not signed | Windows cannot tell whether the files were changed | Signing is recommended for production, not required. Get a code signing certificate if you want it |
| 3 | Partly | No log of who looked at the pages, who read or changed a Key Vault secret, or who read storage directly. Opened policy records, publishes, access changes and alert changes do get a line. The audit log of Key Vault is a choice your company can switch on, and an auditor will probably ask for it | A person with direct access to storage can read a record without a trace | Send those Azure logs to `touchdown-logs` |
| 4 | Fixed in 1.2.0 | The relay and the web app shared one working storage account | The web app has its own storage account now. In the relay's account it can only read the table `Runs` and add to `touchdown-test` | Nothing |
| 5 | By design | Every admin can open policy records and see reasons for declining. Viewers cannot | Someone who may change the checklist can also read why people declined | HR asks IT for a record, and each opened record is written down |
| 6 | Open | The apps, storage and Key Vault can be reached from the internet | Sign-in and certificates are the only barrier | Private endpoints and network limits. This raises the cost |
| 7 | Open | No outside security test on record | Unknown problems may remain | Test before production |
| 8 | Open | Key Vault purge protection is not set by the template | Someone with enough rights could erase a deleted secret early | Turn it on. This cannot be undone |
| 9 | By design | Each part has one copy in one region | An outage delays news, also the few minutes when Azure moves the apps to another server. Computers keep their reports and send them later | Accept, or pay for a second copy |
| 10 | By design | Local logs stay on the computer after Touchdown is finished, so IT can look back | Names and policy answers remain, readable by administrators | Uninstall Touchdown, or agree on a clean-up |
| 11 | Partly | **A web page can change what every new computer shows.** One admin is enough, and nobody else has to approve. `linkSites` limits where links go. Setup asks for that list, and somebody can answer `any` | A stolen admin session can put a false link, false wording or another policy in front of new people | Give Setup your own sites when it asks. They come into the script for Intune (`linkSites`). The Configurator asks once more before the policy is taken out. Keep the list of admins short. Require multifactor sign-in and a managed computer for this app with Conditional Access |
| 12 | Partly | The lines about changes say what changed now. They are still in the ordinary app log, kept 30 days, and the web app writes them itself | Older changes are only visible as versions, with an object ID. An app that is broken into could write false lines | Keep `FunctionAppLogs` longer, or turn on storage logs |
| 13 | Fixed in 1.2.0 for normal use | Older checklists, access lists and alert places could be overwritten for good by the web app | Azure keeps older versions now, and the web app cannot delete them. An Azure owner still can, so it is no proof against an owner | A retention rule on a separate container, if you need proof |
| 14 | Open | Removing someone from a group or in Entra does not end a sign-in that is already open | They keep their role until that sign-in ends. Taking them off the access list works within 30 seconds, also for a line of their own. A new viewer line for the person works too | Change the access list, and revoke their sessions in Entra |
| 15 | Partly | The Configurator compares with `builtin.json`. Setup updates it each time it makes a script. `Build-TouchdownPackage.ps1` does not | The Configurator may accept something a computer refuses. The computer then keeps its last good checklist | After a build of your own, run `Set-TouchdownChecklist.ps1` |
| 16 | Open | Someone who already listens to instant updates can keep listening after they lose their role. The page itself stops, but a changed page would not have to | They could see progress, but no record numbers or reasons, until the connection drops | Turn instant updates off, or restart SignalR |
| 17 | By design | The report puts a day, a week or a month of personal data in mailboxes, and so does the daily summary. It is off until somebody asks for it | It stays there under your mail rules, not the 30 days or 365 days used in Azure | Send it to one shared mailbox with a retention rule, and leave out the person or the policy answer when nobody needs them |
| 18 | Open | **An admin can send alerts outside your company.** Touchdown cannot tell whose Teams or Slack a link belongs to, and does not check the domain of an email address | One stolen admin session can send names, computer names and policy answers to someone else | Keep the list of admins short. Look at Alerts in the Configurator now and then. Limit outside recipients in Exchange |
| 19 | Open | The web app can write over any secret in this vault, not only `alert-` ones. Azure cannot limit the right to a part of the name | Alerts can be stopped or sent elsewhere. Nothing can be read, and Key Vault keeps the earlier version | Keep other secrets out of this vault |
| 20 | Fixed in 1.2.0 | The log did not say which alert place an admin changed, or how | The line says what was added, removed or changed. Copies from before each change are in `touchdown-access`, folder `history` | Nothing |
| 21 | Open, only after an update from an old setup | After the move, the old secret `touchdown-webhooks` still has the old links | Someone who may read secrets can still find a link that was removed in the Configurator | When alerts work, delete that secret, and delete old workflows in Teams and webhooks in Slack |
| 22 | Open | A removed link is written over, not erased. The earlier version stays in Key Vault | The link works until it is deleted in Teams or Slack | Always delete the workflow or webhook too. The Configurator and the script say so when a place is removed |
| 23 | By design | The approximate location of a setup is on by default, also after an update of an older setup | It shows the home area of someone who sets up a computer at home, to admins and viewers | Decide before you run the deployment. `-ImagedAt:$false` turns it off |
| 24 | By design | An admin can be added by address. Within 7 days, whoever signs in with that address becomes admin | A typing mistake, or an address that went to somebody else, gives the wrong person the role | Check the address when you add an admin. Or add a group, which goes by its object ID |
| 25 | Open | Older versions of files in the records storage are never cleaned up | Names and addresses of former admins stay in old versions | A lifecycle rule in Azure, for the number of days your company wants |
| 26 | Open | The pages allow scripts that are written inside the page itself (`script-src 'unsafe-inline'`) | If somebody ever found a way to put text on a page as code, the browser would run it. No such way was found: the pages only write plain text | Move the scripts to files of their own, or give each one a code that the browser checks |
| 27 | By design | With `-WallTv`, which is off by default, three addresses of the web app open without a Microsoft sign-in, in the same app as Live and the Configurator | A mistake there, or in how Azure compares the paths, could open more. Strangers can also use up time of the small server | Leave it off if you have no TVs. The deployment checks from outside and switches it off when something else is open. A separate small app for TVs would be stronger, and costs more |

## 10. Monitoring and incidents

| To find | Look in |
|---|---|
| Refused computers | Live shows a note with the count and the reason. Or `FunctionAppLogs`, search "Refused" |
| A computer over its limits | `FunctionAppLogs`, search "DROPPED" or "HELD BACK" |
| Alerts or history that could not be delivered | Live shows a note with the count, checked every 15 minutes. It also shows how many alerts were dropped, and an Intune certificate that ends within 60 days. `Azure\Restore-TouchdownQueue.ps1` shows what waits and can send it again |
| The relay stopped, refuses many computers, or could not send an alert | An email from Azure, if `-TroubleEmail` is on. Setup asks for the address. It is off by default |
| Settings that are not right anymore | `.\Start-TouchdownSetup.ps1 -Check`, by hand or on a schedule. It checks, for example, that the relay still asks for a certificate, that no address is left out of that, that Microsoft sign-in is on for the pages and only for your company, that no app has more rights in Entra than it should, that no script left access behind, and that only the addresses for TVs open without it |
| A daily summary that was not sent, or may not have arrived | `FunctionAppLogs`, search "daily summary". Each one that was sent has a `notification` line in `TouchdownEvents_CL` |
| Everything one computer reported | `TouchdownEvents_CL`, by `DeviceId` or `Serial` |
| TVs, and somebody who guesses codes | `FunctionAppLogs`, search "AUDIT" with `tv-code`, `tv-added`, `tv-change`, `tv-extend`, `tv-people`, `tv-remove`, `signage` (screens, playlists and groups) or `tv-guess`. `tv-people` says who turned names of people on or off for which TV. An admin is there by object ID, a TV by its name and ID. Never the code or the cookie |
| Who changed the checklist, the access list or the alerts, and who opened a policy record or was refused one | `FunctionAppLogs`, search "AUDIT", with what changed, by ID and kind. A refused record has the number that was asked for. The object ID can be looked up in Entra. Earlier versions of the access list and the alert places are in `touchdown-access`, folder `history` |

| If this happens | Do this |
|---|---|
| The code of a TV went to the wrong person, or a TV is gone | **Digital signage**: cancel the code, or open the display and choose **Revoke** |
| A computer is stolen or misused | Retire or wipe it in Intune. The relay refuses it within about 10 minutes of it leaving Intune |
| An alert link leaks | Delete it in Teams or Slack first, because the link keeps working until then. Make a new one, and replace it in the Configurator, under Alerts (Edit), or with `Azure\Add-TouchdownAlerts.ps1` |
| The mailbox is misused | Remove the role assignment in Exchange. It can take up to 2 hours to stop |
| The relay is suspect | Stop the relay app. Computers keep their reports. Then remove its roles and Graph permission, and deploy again |
| The web app is suspect | Stop the web app. Setups are not affected |
| An admin account is taken over | Take them off the access list, revoke their sessions in Entra, then open the Configurator, look at History and publish the last good version. Check every place under Alerts, also who gets the emails, and paste new links. If you cannot get in: `Set-TouchdownAdmin.ps1` and `Set-TouchdownChecklist.ps1` |

## 11. Outside code and services

- **Microsoft services used:** Azure Functions, Storage, Key Vault, Log Analytics, SignalR (optional), Entra ID, Intune, Microsoft Graph and Exchange Online (optional).
- **In the relay and the web app:** no added PowerShell modules or web libraries. The relay uses Microsoft's Functions extension bundle, version 4, for its queues. The web app uses none.
- **For administrators:** Microsoft's `Az.Accounts` module, and `ExchangeOnlineManagement` for email. The lab and `Build-TouchdownPackage.ps1 -Upload` still use `Microsoft.Graph.Authentication`. No script in `Azure` uses a device code.
- **On computers:** no added modules. The separate Do not disturb script is written by others under the MIT license. Its license and notices are in `Intune\DoNotDisturb`.

## 12. How to check these claims

| Claim | How |
|---|---|
| The relay refuses callers without a certificate | Open `https://<relay>/events` in a browser. Azure should refuse it |
| Client certificate is required | Azure portal, relay app, Configuration: client certificate mode is "Require". Setup's `-Check` looks at this too |
| The relay's two Graph permissions are read-only | Entra, Enterprise applications, the relay's managed identity, Permissions |
| The web app has no right in Graph, or only the one for apps | The same place, for the web app's managed identity: nothing, or only `DeviceManagementApps.Read.All`. Setup's `-Check` looks at this too |
| It can send from one mailbox only | Exchange PowerShell: `Test-ServicePrincipalAuthorization -Identity <relay object ID> -Resource <mailbox>`. Try the alert mailbox, then another one |
| Storage keys are off | All three storage accounts, Configuration: storage account key access is disabled |
| The relay cannot change records | Records storage, `policy-records`, Access control: the role is `Touchdown record writer`, with read and add only |
| Retention rule and its state | `policy-records`, Access policy |
| The report goes only to the right people | Configurator, under Alerts, shows which places get it and their addresses. Or `Azure\Set-TouchdownWebhook.ps1 -VaultName <vault> -List`, and the file `alerts.json` in `touchdown-access` |
| The web app cannot read an alert link | Key Vault, Access control: `Touchdown alert link writer` has one right, to set a secret. The app has no other role there |
| The web app can only add to the test queue | Working storage, queue `touchdown-test`, Access control: Storage Queue Data Message Sender |
| Only assigned people can open the pages | Entra, `Touchdown live view`, Properties: assignment required is "Yes" |
| The web app can write only next to the checklist | Records storage, `touchdown-config` and `touchdown-access`, Access control: `Touchdown checklist writer` has read, write and add, and no delete. On `policy-records` the app is only a reader |
| The web app cannot reach the relay's files | `touchdown<suffix>`, Access control: the web app is not there. Only on the table `Runs` and the queue `touchdown-test` |
| No person keeps a right on files or links | Records storage and Key Vault, Access control: no assignment with the description "Touchdown: only while a script runs", unless a script runs now |
| A viewer cannot change anything | Sign in as a viewer and open `/builder` and `/api/builder`. The first goes to `/live`, the second says no |
| The numbers hold no names | Sign in, open `/metrics/data?days=30`, and search it for a person, a computer name or a serial number from Live |
| Digital signage holds no person | Sign in, open `/wall-data`, and search it for a user name, an email address, a model or a location |
| Nothing opens without a sign-in, or only three addresses with `-WallTv` | Web app, Authentication: `excludedPaths` is empty, or has `/tv`, `/tv-code` and `/tv-data`. In the second case, in a private window `/tv` opens, and `/live`, `/live/data`, `/wall` and `/builder` ask for a sign-in. Setup's `-Check` tries this too |
| A made-up sign-in does nothing | `curl.exe -i -H "X-MS-CLIENT-PRINCIPAL-ID: 99999999-9999-4999-8999-999999999999" https://<web app>/tv-data` says "This TV is not added". The same for `/live/data` goes to the Microsoft sign-in |
| The tests pass | `pwsh -File .\Tests\Run-Tests.ps1` |

Everything the template builds is in `Azure\azuredeploy.json`.

## 13. Questions for the review

1. How many days must policy records be protected, and may the rule be locked?
2. Who should be an admin? They can read policy records and change what every new computer shows. With `-AppSearch` they also see the names of all Windows apps in Intune.
3. Is a year the right time for history, and what is the rule for people who leave?
4. Must the Azure parts be closed off from the internet?
5. Will you sign the scripts, and with which code signing certificate?
6. Is the inspection exception for the relay address accepted? Traffic inspection breaks the certificate check.
