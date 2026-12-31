# Touchdown security architecture

For an IT Security review. It describes the code in this repository, and says where a protection is weak or missing. How each part works in detail is in [ARCHITECTURE.md](ARCHITECTURE.md).

| | |
|---|---|
| Version described | 1.1.7 |
| Status | In testing. Not in production |
| Where it runs | Your own Azure subscription and Microsoft tenant. The people who make Touchdown have no access and receive no data |
| Outside review | No penetration test or outside code review is on record |

Names in `<angle brackets>` differ for each deployment.

## 1. Summary for the reviewer

Touchdown shows a checklist to a person on a new Windows computer, and reports the progress to IT. It can also ask the person to accept a policy, and keeps a record of the answer.

**The main protections**

- Computers prove who they are with the certificate Intune gave them. The relay also looks each one up in your Intune. There is no password, key or webhook address on a computer.
- The Azure parts sign in to each other with managed identities. Storage keys and SignalR keys are switched off.
- Both application permissions in Microsoft Graph are read-only: `DeviceManagementManagedDevices.Read.All` and `DeviceManagementServiceConfig.Read.All`.
- The relay can add policy records, but has no right to change or delete one.
- Only people you add can open the live page. There are two roles, admin and viewer. The app checks the role itself for every request.

**What to look at first**

1. [Accepted risks and gaps](#9-accepted-risks-and-gaps), mainly the unlocked retention rule, unsigned scripts and missing access logs.
2. [What a policy record proves](#6-what-a-policy-record-proves), and what it does not.
3. [Permissions](#4-identities-and-permissions).
4. A web page can now change what every new computer shows. See gap 11.

**Touchdown is a setup record, not a security control.** Do not use a green tick to decide whether a computer is safe or may connect. Use Intune compliance for that.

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
        L["Live page<br/>Function app"]
        ST["Working storage<br/>status and queues"]
        REC["Records storage<br/>checklist and policy records"]
        KV["Key Vault"]
        LA["Log Analytics"]
        SR["SignalR<br/>optional"]
        R --> ST
        R --> REC
        KV --> R
        R --> LA
        ST --> L
        REC --> L
        R -.-> SR
    end
    S -->|"2. HTTPS and device certificate"| R
    R -->|"checklist"| S
    R -->|"3. is this device ours?"| INT["Intune, through Graph"]
    R -->|"4. alerts"| OUT["Teams, Slack or email"]
    IT["IT staff"] -->|"5. Microsoft sign-in"| L
    SR -.->|"changes only"| IT
```

| Boundary | What is not trusted | What checks it |
|---|---|---|
| 1. Person to SYSTEM | Everything the window writes | People can add files to the drop folder but not list it. The person is taken from the file's owner, not its text. Links and files over 16 KB are deleted. Only known event types and checklist items pass |
| 2. Computer to relay | The network and the computer | TLS 1.2 or newer, a client certificate, an issuer check, an Intune lookup, size and type checks, and daily limits |
| 3. Relay to Intune | | Managed identity, read-only |
| 4. Relay to channels | Text that came from a computer | Cleaned of hidden characters, shortened, and encoded for each channel |
| 5. Browser to live page | The browser | Microsoft Entra sign-in with assignment required. The page puts data in as text, never as HTML. A content security policy limits where it can connect |

A local administrator controls everything on their own computer, so boundary 1 does not hold against them.

## 3. How a computer is checked

Azure requires a client certificate on the relay, but does not check who issued it. The relay does that itself (`Test-TdClientCertificate` and `Resolve-TdCaller` in `Relay\Modules\Touchdown.Relay\Touchdown.Relay.psm1`):

1. The certificate must be in date, meant for client sign-in, and lead to an Intune root certificate you saved during setup. The computer's own list of trusted issuers is not used. With no saved certificates, everyone is refused.
2. The name on it must be an Intune device ID.
3. That device must be in your Intune. **This is the step that keeps other companies' computers out,** because Intune certificates share the same issuer.
4. A failed check gives `403`, with no reason sent back. The reason is in the relay's log. A bad report gives `400`. If Intune cannot be reached, the answer is `503`, never "allowed".

Good to know:

- A lookup is remembered for 10 minutes, so a device removed from Intune can report for that long. "Not ours" is remembered for 3 minutes.
- Certificate revocation is not checked. The Intune lookup takes its place.
- The sender never follows a redirect, so the certificate and report cannot be sent on to another address.
- **Never turn off "client certificate required" on the relay.** Azure passes the certificate on in a header. Without the setting, a caller could write that header.

**Proven:** which device sent the report. **Not proven:** which person used it, the times, and the results. Those are what the computer says.

## 4. Identities and permissions

### Always on

| Identity | Can | Cannot |
|---|---|---|
| Relay (managed identity) | Graph: read Intune devices, `DeviceManagementManagedDevices.Read.All` | Change anything in Intune or Entra |
| | Graph: read the Intune service settings, `DeviceManagementServiceConfig.Read.All`. Touchdown only uses it for the group tag of Autopilot devices. The permission is wider: it can also read Autopilot profiles, enrollment settings, Apple and Google connection settings and terms and conditions, for the whole company | Change any of it |
| | Working storage: Blob Data Owner, Queue Data Contributor, Table Data Contributor | |
| | `touchdown-config`: read | Change the checklist |
| | `policy-records`: read and add, through a custom role | Change or delete a record |
| | Key Vault: read secrets | Change secrets |
| | Log Analytics: send to one data collection rule | Read the history |
| | Log Analytics workspace: run a query, through a custom role with one action (`workspaces/query/read`) | Read a table, by what Microsoft writes about this action. Not tried in a real Azure yet |
| | SignalR, if used: send, through a custom role | Manage SignalR |
| | Exchange, if email is used: `Application Mail.Send`, limited to one mailbox | Send from any other mailbox |
| Live page (managed identity) | Working storage: Blob Data Owner, Table Data Reader | Change the run status, read queues |
| | `policy-records`: read | Add, change or delete a record |
| | `touchdown-config`: read, add and change, through a custom role on that container only | Delete a file there |
| | Key Vault: save a secret, through a custom role with one right (`secrets/setSecret`) | Read, list or delete a secret |
| | Queue `touchdown-test`: add a message | Read it, or use another queue |
| | SignalR, if used: make listening tickets, through a custom role | |
| Sender on each computer | SYSTEM on that computer | Read anything from Azure except the checklist |
| Window on each computer | What the person can do, without admin rights | Open the logs, the private folder or the certificate's key |

**Email.** The relay must never get `Mail.Send` in Entra. That permission covers every mailbox, and it adds to the Exchange one instead of being limited by it. `Azure\Set-TouchdownMailbox.ps1` sets up the limited kind with [Exchange role-based access for applications](https://learn.microsoft.com/en-us/Exchange/permissions-exo/application-rbac), and asks Exchange to confirm that this mailbox is allowed and another one is not.

**Daily summary.** Optional, and only for email places that ask for it. It leaves from the same mailbox with the same permission, so it adds no rights. It puts a whole day in one email: sign-in names, computer names, policy answers with record numbers, and, unless the place is set to no technical details, serial numbers, models, Windows versions and app errors. The same rows are attached as a CSV file. A reason for declining is never in it. Recipients come only from `alerts.json`, or from the older list in Key Vault. Touchdown does not check that they are inside your company, so every admin of the builder page, and whoever can change that file, decides who gets it.

**Teams and Slack.** Touchdown has no permission in either. It posts to a webhook link that you make. Anyone who has that link can post to the channel, so it is kept only in Key Vault, one secret for each place. An admin can paste a new link on the Alerts tab but never see a saved one: the live page can save a secret, not read it. Links are only accepted when they point to Teams workflows or Slack, and the relay checks that again before it posts. A link is never in an answer, a log line, an error or `alerts.json`. Tests check this, also when Key Vault or Teams fails.

### Only while an administrator sets it up

| Who | Needs | Keeps afterwards |
|---|---|---|
| Person who runs the deployment | Owner on the resource group, and in Entra Privileged Role Administrator (lets the relay read Intune devices) and Cloud Application Administrator (the sign-in of the live view). Global Administrator has both. Owner on the subscription only when the group has to be made or an Azure service has to be switched on. Graph, as that person: `Application.ReadWrite.All`, `AppRoleAssignment.ReadWrite.All`, `User.Read` | Key Vault Secrets Officer, Blob Data Contributor on `touchdown-config`, and access to the live page |
| Person who sets up email | Exchange Administrator | Nothing from Touchdown |
| Person who looks up policy records | Storage Blob Data Reader on `policy-records`. Give it only to the people who need it: it shows every record, with any reason for declining | That role, until someone removes it |
| Person who uploads to Intune | An Intune role that can manage apps or scripts | Nothing from Touchdown |

The Graph approvals attach to Microsoft's shared PowerShell app and stay until someone removes them. Review them after setup.

### The live page

- The app registration `Touchdown live view` accepts your tenant only and has no secret.
- "Assignment required" is switched on, and the deployment turns it back on if it finds it off.
- The code also checks that Azure sign-in is on and that a signed-in person is present. If not, it returns no data.
- Who someone is comes only from the headers Azure adds after sign-in. The object ID in two of them must agree. If Azure sign-in is switched off, the headers are not believed and nobody gets in.
- What they may do comes only from `access.json`. Viewers see runs. Only admins can open policy records, see reasons for declining, change the checklist or change the access list.
- The live data is prepared once and shared for 2.5 seconds, in memory only. Admins and viewers each have their own copy, and the role is checked before either is used. Logs and policy records are never shared this way.
- The runs from 7 to 30 days ago are shared for 60 seconds, in memory only. Admins and viewers each have their own copy here too. Logs are not in it.
- The Metrics page has the same sign-in and access list as the live page. Both roles see the same numbers. Its data has no names of people or computers, no serial numbers and no device or run IDs. It has the day, the site, the make and model, times in minutes, the highest network speed during setup, the policy answer, and the names of apps and issues, one line for each setup.
- That is not the same as anonymous. In a small company, a rare model on a quiet day can point to one person. Everyone who can open the page can already see that person on the live page.
- Names of apps, models and sites come from computers. The Metrics page puts them in as text, never as HTML, and its content security policy is the same as that of the live page.
- The live data has the Intune device ID of each computer, so the page can tell that a computer was set up again. Viewers and instant updates get it too.
- A person's own line wins over their groups. Otherwise the highest role of their groups counts.
- If the access list cannot be read, nobody gets in.
- The app registration has `groupMembershipClaims` set to `ApplicationGroup`. A sign-in then only names groups assigned directly to this app, and only for direct members. *Not proven here.*
- A change needs a JSON request, a header only our own page adds, and this site as its origin. Another website cannot make an admin's browser send all three.
- Each publish, access change and opened policy record writes a line with the time, the object ID, what it was and the result. No names of people and no contents.
- The builder page puts everything from the server in as text, never as HTML. Its content security policy lets it connect only to its own site, and show only pictures that are inside the page itself.
- The page hides what a viewer may not open. That is only to keep the page tidy. The server checks the role for every request.
- Changes that are not published are kept in the admin's browser (local storage): the checklist with its links, wording and pictures. No list of people, no alert places, no webhook links and no sign-in details. On a shared computer, publish or throw away the changes before signing out.
- A webhook link that an admin pastes on the Alerts tab is only in a hidden box and in the one request that saves it. It is not in local storage, the address, the list of changes, a message on the page or the browser's console. The box is emptied after saving, cancelling or leaving the tab. The Show button shows it on that screen until then.
- Multifactor sign-in is not enforced by Touchdown. Use Conditional Access.

## 5. Data

### What is collected

| Kind | Examples |
|---|---|
| About the person | Sign-in name, email address, policy answer, reason for declining (optional, unless the checklist sets a minimum length) |
| About the computer | Name, serial number, make, model, Windows version, group tag, security state such as BitLocker and Secure Boot |
| About the setup | Installed programs, app and script results, errors, whether OneDrive is signed in, backing up and syncing, health readings, times, when each part of the setup began and ended, install time for each app |

**Left out on purpose:** what scripts print, values in install commands, Wi-Fi and VPN names, and names of local accounts. Values in install commands become `***`. Other log lines go through a filter for passwords, keys and tokens (`Hide-TdSecret`). A filter like this lowers the risk, but cannot promise to catch every secret.

The computer itself does not send its location or internet address. The relay does see the address a report comes from. It uses it once to look up an approximate place, and keeps only the place.

### The approximate place

- It can be a city. For someone who sets up a computer at home, that is the area they live in. Together with their name this is personal data. Mention it to staff, and check if your works council or privacy team has to agree.
- Admins and viewers of the live page both see it.
- It is a guess from MaxMind GeoLite2 data, through Microsoft. A VPN, a mobile network or a proxy shows another place. Do not use it to prove where somebody was.
- Touchdown never saves the internet address, and never writes it in a log line, an error or an answer. The relay remembers it in memory for up to 12 hours, so an office is looked up only once.
- **One place outside Touchdown:** if an admin turned on query auditing for the workspace (table `LAQueryLogs`), Azure writes down each query, and the address is in it. Azure's own web server logs, if somebody turns them on for the relay, have it too.
- Off for the whole company: `-ImagedAt:$false`, which sets `TOUCHDOWN_LOCATION` to `off`. Places that were saved before stay until their setups are removed (30 days without a report, unless you changed that).

### Where it is and for how long

| Place | Holds | Kept |
|---|---|---|
| Working storage, table `Runs` | Status, recent log lines, and a few times and app results for the Metrics page | 30 days after the last report. Unfinished runs: 365 days, also when only the policy is still open or declined |
| Working storage, queues | Items on their way | Until handled. Items that failed 8 times: up to 7 days |
| Records storage, `policy-records` | One data file and one printable page for each answer, and policy documents | Protected for 365 days by default. **Nothing deletes them after that** |
| Records storage, `touchdown-config` | The checklist and older copies (with the object ID of who published), the built-in checklist, the access list with work addresses and object IDs, the places alerts go to with email addresses (no links), and uploaded policy documents | Until you delete them |
| Log Analytics, `TouchdownEvents_CL` | Every event | 365 days by default |
| Log Analytics, app logs | The apps' own messages, with computer names and device IDs | 30 days |
| Key Vault | Webhook links, and in older setups the list with email addresses for alerts | Until changed. Earlier versions of a secret stay readable for people who may read secrets. Deleted secrets can be restored for 30 days |
| The computer, `C:\ProgramData\Touchdown\Logs` | The local logs | Stay on the computer. Only SYSTEM and administrators can open them |
| Teams, Slack or email | The alerts | Your own rules there |
| The alert mailbox and the mailboxes of the recipients | The daily summary with its CSV file. A copy stays in Sent Items | Your own rules there. Touchdown never deletes one |

Storage, history and secrets are in the Azure region you pick. Teams, Slack and email keep alerts where they keep everything else.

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
- A record is made once. A repeated delivery finds the first one, and nothing is overwritten.
- **A local administrator could fake an answer from their own computer.** So could someone using an unlocked computer that is signed in as another person.
- Records are not digitally signed. Their protection is the storage rule and the relay's limited rights.
- **An answer is kept in three steps, and a step only lets go when the next one has it.** The window keeps it in the person's own progress file. The sender's note is written to the disk before the window lets go. The sender saves it in its queue before it removes the note. The same answer can come more than once after a crash. The sender knows it by the time of the decision, so it is recorded once. If the window can neither hand over nor save an answer, it writes event 1004, and the person is asked again at the next sign-in.
- A person can change their own progress file, so an answer proves what was sent from their account, not more than that.

Whether this is enough as legal evidence is a question for a lawyer.

## 7. Protection on the computer

- The installer makes its folders together with their permissions. A folder that someone planted is moved aside, and a link is removed.
- The private folder, logs and program files cannot be changed by people without admin rights.
- Progress is kept twice, in the same folder with the same permissions. If both copies are damaged, the run is put together again from the audit log, which only SYSTEM and administrators can open. The log says whose run it was, by account ID (SID). A run from before a reset by IT is not brought back.
- An online checklist has less power than the built-in one. It cannot add a program to open, a scheduled task or a check script, and it cannot change the relay address. SYSTEM checks it before use, and the window checks it again. One bad line refuses the whole checklist.
- An online checklist can carry three pictures (two logos and an icon). Only PNG written as text is taken, never a web address or a file path, so showing one makes no connection. The window checks the length (40,000 characters), the kind and the size (1000 pixels a side) before it unpacks a picture. It does this as the signed-in person, not as SYSTEM. A picture that fails is left out.
- An online checklist can change the wording of buttons and headings, but not the warning that declining signs the person out and loses unsaved work. The log and the policy record do not use the changed button words.
- After the first person is done, everything but the logs and a small registry note is removed.
- For the OneDrive step the window reads, as the person: OneDrive's work account in their registry, where Windows keeps Desktop, Documents and Pictures, and the sync state of those folders. It opens no files and changes nothing. Only the outcome is logged, such as "Your Pictures folder is not backed up yet", never a path, file name or account. An online checklist can only switch the folder part (`backup`) on or off.
- If the policy is set to sign people out when they decline, Windows closes their programs without asking. Unsaved work is lost. The window warns them first.

## 8. Threats and what stops them

| Threat | Protection | What is left |
|---|---|---|
| A stranger sends fake reports | Certificate, issuer check, Intune lookup | None known, as long as the client certificate setting stays on |
| A person without admin rights fakes their own progress | None. The checks run as them | They can fool the checklist, not another person's run |
| A person writes a note as someone else | The file's owner decides who it is | Local administrators can |
| A stolen device certificate | Only SYSTEM and administrators can use the key. Removing the device from Intune stops it within about 10 minutes | Until it is removed, it can report as that computer |
| A computer makes up its address to appear somewhere else | Only the last entry of `X-Forwarded-For` counts, and Azure should write that one. Not tried in a real Azure yet | A VPN shows another place |
| Text in that header changes the query | It has to be an internet address, and is written out again before it goes into the query | |
| A computer chooses its own site | The group tag comes from Intune, not from the computer | Someone with admin rights on it could copy another serial number. The site is information, not a security control |
| A flood from one computer | Each day: 5,000 events, 200 saved runs, 30 messages, 40 policy records | Many computers at once could still fill the small server. There is no firewall or flood protection in front of it |
| Harmful text in a name or log line | Cleaned by the relay, encoded in pages and messages | |
| Someone changes the checklist | Only admins on the access list, and people with a write role on `touchdown-config`. Computers refuse new programs, tasks and scripts. The one before is kept | An admin account that is taken over can change wording, button texts, pictures, links and the policy on every new computer. For example, it could swap the words on Accept and Decline. The record keeps what was really chosen, not the button text. See gap 11 |
| Another website makes an admin's browser publish something | Origin, a special header and the content type are all checked | Harmful code inside our own page would get past this |
| Someone puts code in a name, a text or a problem message | It is always shown as text. Tests check this | A mistake in the page itself |
| Someone makes themselves an admin | Only an admin can change the list. The deployment never overwrites one | Anyone who can write in `touchdown-config` can change it, such as an Azure owner. That is also the way back in |
| An old work address goes to a new person | The object ID is filled in at the first sign-in, and only that ID counts from then on | An address added for someone who never signed in stays open until it is used |
| Harmful text in the daily CSV file | A cell that starts like a formula gets a `'` in front, so Excel does not run it | |
| The daily summary goes to the wrong people | Only admins of the builder page and people who can write in `touchdown-config` can change the recipients. Each change leaves a line in the log. A place can leave out technical details | An email can be forwarded, and cannot be taken back. See gaps 17 and 18 |
| A daily summary is sent twice, or never | The day is claimed before it is sent. Failures are tried again for a little over 2 hours, then logged | When nobody can tell whether it left, it is not sent again |
| Someone uses the "send now" road | It goes through Azure's own management, and needs Contributor or higher on the relay. It only sends to a place that is already set up | It leaves a line in the history |
| Someone changes a policy record | The relay cannot. A retention rule blocks changes and deletion | The rule is unlocked. See gap 1 |
| The live page app is broken into | It cannot read a webhook link, change run status or change records | It can read all records, change files in the storage the relay also uses (gap 4), and replace the online checklist, its older copies, `builtin.json`, the access list and the places alerts go to. It can write over any secret in the vault (gap 19). So it can stop alerts or send them somewhere else. Computers still refuse what their own built-in checklist does not allow |
| Someone uses the test button to flood a channel or send their own words | The message is fixed. One a minute for each place, 10 an hour in all | The count is in memory, so it starts again when the app restarts |
| Someone saves a link that points inside your network or to another site | Only Teams workflow and Slack addresses are accepted, checked twice, and a redirect is not followed | Those services are open to everyone. See gap 18 |
| The relay is broken into | It cannot change Intune, change records or send from other mailboxes | It can read device details and webhook links, fake status, and add false records |
| A harmful Touchdown release | Scripts can be signed, also the platform script, and then Windows refuses changed files | Signing is not required. See gap 2. Intune only checks the platform script's own signature when "Enforce script signature check" is on |

## 9. Accepted risks and gaps

These are true of the code today.

| # | Gap | Effect | Fix |
|---|---|---|---|
| 1 | The retention rule on policy records is **unlocked** | Someone with enough rights in Azure can shorten or remove it, then delete records | Decide the number of days, then lock it. **Locking cannot be undone** |
| 2 | Scripts are only signed when you build with `-CertificateThumbprint` | Windows cannot tell whether the files were changed | Require a code signing certificate for production |
| 3 | No log of who looked at the live page, who read or changed a Key Vault secret, or who read storage directly. Opened policy records, publishes, access changes and alert changes on the page do get a line | A person with direct access to storage can read a record without a trace | Send those Azure logs to `touchdown-logs` |
| 4 | The relay and the live page share one working storage account, where both are Blob Data Owner | Breaking into the live page could be used against the relay | Give each app its own storage account |
| 5 | Closed for viewers: they can no longer open records or see reasons. Every admin can | Someone who may change the checklist can also read why people declined | Accepted: HR asks IT for a record, and each opened record is written down |
| 6 | The apps, storage and Key Vault can be reached from the internet | Sign-in and certificates are the only barrier | Private endpoints and network limits. This raises the cost |
| 7 | No outside security test on record | Unknown problems may remain | Test before production |
| 8 | Key Vault purge protection is not set by the template | Someone with enough rights could erase a deleted secret early | Turn it on. This cannot be undone |
| 9 | Each part has one copy in one region | An outage delays news. Computers keep their reports and send them later | Accept, or pay for a second copy |
| 10 | Local logs stay on the computer after Touchdown is finished | Names and policy answers remain, readable by administrators | Uninstall Touchdown, or agree on a clean-up |
| 11 | **A web page can change what every new computer shows.** One admin is enough, and nobody else has to approve | A stolen admin session can put a false link, false wording or another policy in front of new people | Keep the list of admins short. Require multifactor sign-in and a managed computer for this app with Conditional Access |
| 12 | The lines about changes are in the ordinary app log, kept 30 days. The live page app writes them itself | Older changes are only visible as versions, with an object ID. An app that is broken into could write false lines | Keep `FunctionAppLogs` longer, or turn on storage logs |
| 13 | Older checklists can be overwritten by the live page app | History helps you go back. It is not proof | Turn on blob versioning, or a retention rule on a separate container |
| 14 | Removing someone from a group or in Entra does not end a sign-in that is already open | They keep their role until that sign-in ends. Taking them off the access list works within 30 seconds, also for a line of their own. A new viewer line for the person works too | Change the access list, and revoke their sessions in Entra |
| 15 | The builder compares with `builtin.json`, which is only as new as the last run of `Set-TouchdownChecklist.ps1` | The builder may accept something a computer refuses. The computer then keeps its last good checklist | Run the script after every new package |
| 16 | Someone who already listens to instant updates keeps listening after they lose their role | They see progress, but no record numbers or reasons, until they reload or the connection drops | Turn instant updates off, or restart SignalR |
| 17 | The daily summary puts a day of personal data in mailboxes | It stays there under your mail rules, not the 30 days or 365 days used in Azure | Send it to one shared mailbox with a retention rule, or use a place without technical details |
| 18 | **An admin can send alerts outside your company.** Touchdown cannot tell whose Teams or Slack a link belongs to, and does not check the domain of an email address | One stolen admin session can send names, computer names and policy answers to someone else | Keep the list of admins short. Look at the Alerts tab now and then. Limit outside recipients in Exchange |
| 19 | The live page can write over any secret in this vault, not only `alert-` ones. Azure cannot limit the right to a part of the name | Alerts can be stopped or sent elsewhere. Nothing can be read, and Key Vault keeps the earlier version | Keep other secrets out of this vault |
| 20 | The log says that an admin changed a place, not which one or what | You see who and when, but have to compare `alerts.json` yourself. There are no older versions of it | Turn on blob versioning for the records account |
| 21 | After the move, the old secret `touchdown-webhooks` still has the old links | Someone who may read secrets can still find a link that was removed on the page | When alerts work, delete that secret, and delete old workflows in Teams and webhooks in Slack |
| 22 | A removed link is written over, not erased. The earlier version stays in Key Vault | The link works until it is deleted in Teams or Slack | Always delete the workflow or webhook too |
| 23 | The approximate place of a setup is on by default, also after an update of an older setup | It shows the home area of someone who sets up a computer at home, to admins and viewers | Decide before you run the deployment. `-ImagedAt:$false` turns it off |

## 10. Monitoring and incidents

| To find | Look in |
|---|---|
| Refused computers | `FunctionAppLogs`, search "Refused" |
| A computer over its limits | `FunctionAppLogs`, search "DROPPED" or "HELD BACK" |
| Alerts or history that could not be delivered | The live page shows a count, checked every 15 minutes |
| A daily summary that was not sent, or may not have arrived | `FunctionAppLogs`, search "daily summary". Each one that was sent has a `notification` line in `TouchdownEvents_CL` |
| Everything one computer reported | `TouchdownEvents_CL`, by `DeviceId` or `Serial` |
| Who changed the checklist, the access list or the alerts, and who opened a policy record | `FunctionAppLogs`, search "AUDIT". The object ID can be looked up in Entra |

| If this happens | Do this |
|---|---|
| A computer is stolen or misused | Retire or wipe it in Intune. The relay refuses it within about 10 minutes of it leaving Intune |
| A webhook link leaks | Delete it in Teams or Slack first, because the link keeps working until then. Make a new one, and replace it on the Alerts tab of the builder (Edit), or with `Azure\Add-TouchdownAlerts.ps1` |
| The mailbox is misused | Remove the role assignment in Exchange. It can take up to 2 hours to stop |
| The relay is suspect | Stop the relay app. Computers keep their reports. Then remove its roles and Graph permission, and deploy again |
| The live page is suspect | Stop the live page app. Setups are not affected |
| An admin account is taken over | Take them off the access list, revoke their sessions in Entra, then open the builder, look at the versions and publish the last good one. Check every place on the Alerts tab, also who gets the emails, and paste new links. If you cannot get in: `Set-TouchdownAdmin.ps1` and `Set-TouchdownChecklist.ps1` |

## 11. Outside code and services

- **Microsoft services used:** Azure Functions, Storage, Key Vault, Log Analytics, SignalR (optional), Entra ID, Intune, Microsoft Graph and Exchange Online (optional).
- **In the relay and live page:** no added PowerShell modules or web libraries. They use Microsoft's Functions extension bundle, version 4.
- **For administrators:** Microsoft's `Az.Accounts`, `Microsoft.Graph.Authentication` and `ExchangeOnlineManagement` modules.
- **On computers:** no added modules. The separate Do Not Disturb script is written by others under the MIT license. Its license and notices are in `Intune\DoNotDisturb`.

## 12. How to check these claims

| Claim | How |
|---|---|
| The relay refuses callers without a certificate | Open `https://<relay>/events` in a browser. Azure should refuse it |
| Client certificate is required | Azure portal, relay app, Configuration: client certificate mode is "Require" |
| The relay's two Graph permissions are read-only | Entra, Enterprise applications, the relay's managed identity, Permissions |
| It can send from one mailbox only | Exchange PowerShell: `Test-ServicePrincipalAuthorization -Identity <relay object ID> -Resource <mailbox>`. Try the alert mailbox, then another one |
| Storage keys are off | Both storage accounts, Configuration: storage account key access is disabled |
| The relay cannot change records | Records storage, `policy-records`, Access control: the role is `Touchdown record writer`, with read and add only |
| Retention rule and its state | `policy-records`, Access policy |
| The daily summary goes only to the right people | The Alerts tab shows which places get it and their addresses. Or `Azure\Set-TouchdownWebhook.ps1 -VaultName <vault> -List`, and the file `alerts.json` in `touchdown-config` |
| The live page cannot read a webhook link | Key Vault, Access control: `Touchdown alert link writer` has one right, to set a secret. The app has no other role there |
| The live page can only add to the test queue | Working storage, queue `touchdown-test`, Access control: Storage Queue Data Message Sender |
| Only assigned people can open the live page | Entra, `Touchdown live view`, Properties: assignment required is "Yes" |
| The live page can write only next to the checklist | Records storage, `touchdown-config`, Access control: `Touchdown checklist writer` has read, write and add, and no delete. On `policy-records` the app is only a reader |
| A viewer cannot change anything | Sign in as a viewer and open `/builder` and `/api/builder`. The first goes to `/board`, the second says no |
| The numbers hold no names | Sign in, open `/metrics/data?days=30`, and search it for a person, a computer name or a serial number from the live page |
| The tests pass | `pwsh -File .\Tests\Run-Tests.ps1` |

Everything the template builds is in `Azure\azuredeploy.json`.

## 13. Questions for the review

1. How many days must policy records be protected, and may the rule be locked?
2. Who should be an admin? They can read policy records and change what every new computer shows.
3. Is a year the right time for history, and what is the rule for people who leave?
4. Must the Azure parts be closed off from the internet?
5. Which code signing certificate will be used?
6. Is the inspection exception for the relay address accepted? Traffic inspection breaks the certificate check.
