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
- The only application permission in Microsoft Graph is read-only: `DeviceManagementManagedDevices.Read.All`.
- The relay can add policy records, but has no right to change or delete one.
- Only people you add can open the live page.

**What to look at first**

1. [Accepted risks and gaps](#9-accepted-risks-and-gaps), mainly the unlocked retention rule, unsigned scripts and missing access logs.
2. [What a policy record proves](#6-what-a-policy-record-proves), and what it does not.
3. [Permissions](#4-identities-and-permissions).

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
| | Working storage: Blob Data Owner, Queue Data Contributor, Table Data Contributor | |
| | `touchdown-config`: read | Change the checklist |
| | `policy-records`: read and add, through a custom role | Change or delete a record |
| | Key Vault: read secrets | Change secrets |
| | Log Analytics: send to one data collection rule | Read the history |
| | SignalR, if used: send, through a custom role | Manage SignalR |
| | Exchange, if email is used: `Application Mail.Send`, limited to one mailbox | Send from any other mailbox |
| Live page (managed identity) | Working storage: Blob Data Owner, Table Data Reader | Change the run status, read queues or Key Vault |
| | `policy-records`: read | Add, change or delete a record |
| | SignalR, if used: make listening tickets, through a custom role | |
| Sender on each computer | SYSTEM on that computer | Read anything from Azure except the checklist |
| Window on each computer | What the person can do, without admin rights | Open the logs, the private folder or the certificate's key |

**Email.** The relay must never get `Mail.Send` in Entra. That permission covers every mailbox, and it adds to the Exchange one instead of being limited by it. `Azure\Set-TouchdownMailbox.ps1` sets up the limited kind with [Exchange role-based access for applications](https://learn.microsoft.com/en-us/Exchange/permissions-exo/application-rbac), and asks Exchange to confirm that this mailbox is allowed and another one is not.

**Daily summary.** Optional, and only for email places that ask for it. It leaves from the same mailbox with the same permission, so it adds no rights. It puts a whole day in one email: sign-in names, computer names, policy answers with record numbers, and, unless the place is set to no technical details, serial numbers, models, Windows versions and app errors. The same rows are attached as a CSV file. A reason for declining is never in it. Recipients come only from the list in Key Vault. Touchdown does not check that they are inside your company, so whoever can change that secret decides who gets it.

**Teams and Slack.** Touchdown has no permission in either. It posts to a webhook link that you make. Anyone who has that link can post to the channel, so it is kept only in Key Vault.

### Only while an administrator sets it up

| Who | Needs | Keeps afterwards |
|---|---|---|
| Person who runs the deployment | Owner on the resource group, and Privileged Role Administrator. Graph, as that person: `Application.ReadWrite.All`, `AppRoleAssignment.ReadWrite.All`, `User.Read` | Key Vault Secrets Officer, Blob Data Contributor on `touchdown-config`, and access to the live page |
| Person who sets up email | Exchange Administrator | Nothing from Touchdown |
| Person who looks up policy records | Storage Blob Data Reader on `policy-records`. Give it only to the people who need it: it shows every record, with any reason for declining | That role, until someone removes it |
| Person who uploads to Intune | An Intune role that can manage apps or scripts | Nothing from Touchdown |

The Graph approvals attach to Microsoft's shared PowerShell app and stay until someone removes them. Review them after setup.

### The live page

- The app registration `Touchdown live view` accepts your tenant only and has no secret.
- "Assignment required" is switched on, and the deployment turns it back on if it finds it off.
- The code also checks that Azure sign-in is on and that a signed-in person is present. If not, it returns no data.
- Everyone who can open the page sees every computer from the last 7 days, and can open a policy record by its number, including a reason for declining. There are no levels.
- Multifactor sign-in is not enforced by Touchdown. Use Conditional Access.

## 5. Data

### What is collected

| Kind | Examples |
|---|---|
| About the person | Sign-in name, email address, policy answer, optional reason for declining |
| About the computer | Name, serial number, make, model, Windows version, group tag, security state such as BitLocker and Secure Boot |
| About the setup | Installed programs, app and script results, errors, health readings, times |

**Left out on purpose:** what scripts print, values in install commands, location, internet address, Wi-Fi and VPN names, and names of local accounts. Values in install commands become `***`. Other log lines go through a filter for passwords, keys and tokens (`Hide-TdSecret`). A filter like this lowers the risk, but cannot promise to catch every secret.

### Where it is and for how long

| Place | Holds | Kept |
|---|---|---|
| Working storage, table `Runs` | Status and recent log lines | 30 days after the last report. Unfinished runs: 365 days |
| Working storage, queues | Items on their way | Until handled. Items that failed 8 times: up to 7 days |
| Records storage, `policy-records` | One data file and one printable page for each answer, and policy documents | Protected for 365 days by default. **Nothing deletes them after that** |
| Records storage, `touchdown-config` | The checklist, older copies, and uploaded policy documents | Until you delete them |
| Log Analytics, `TouchdownEvents_CL` | Every event | 365 days by default |
| Log Analytics, app logs | The apps' own messages, with computer names and device IDs | 30 days |
| Key Vault | Webhook links and email addresses for alerts | Until changed. Deleted secrets can be restored for 30 days |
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

Whether this is enough as legal evidence is a question for a lawyer.

## 7. Protection on the computer

- The installer makes its folders together with their permissions. A folder that someone planted is moved aside, and a link is removed.
- The private folder, logs and program files cannot be changed by people without admin rights.
- An online checklist has less power than the built-in one. It cannot add a program to open, a scheduled task or a check script, and it cannot change the relay address. SYSTEM checks it before use, and the window checks it again. One bad line refuses the whole checklist.
- After the first person is done, everything but the logs and a small registry note is removed.
- If the policy is set to sign people out when they decline, Windows closes their programs without asking. Unsaved work is lost. The window warns them first.

## 8. Threats and what stops them

| Threat | Protection | What is left |
|---|---|---|
| A stranger sends fake reports | Certificate, issuer check, Intune lookup | None known, as long as the client certificate setting stays on |
| A person without admin rights fakes their own progress | None. The checks run as them | They can fool the checklist, not another person's run |
| A person writes a note as someone else | The file's owner decides who it is | Local administrators can |
| A stolen device certificate | Only SYSTEM and administrators can use the key. Removing the device from Intune stops it within about 10 minutes | Until it is removed, it can report as that computer |
| A flood from one computer | Each day: 5,000 events, 200 saved runs, 30 messages, 40 policy records | Many computers at once could still fill the small server. There is no firewall or flood protection in front of it |
| Harmful text in a name or log line | Cleaned by the relay, encoded in pages and messages | |
| Harmful text in the daily CSV file | A cell that starts like a formula gets a `'` in front, so Excel does not run it | |
| The daily summary goes to the wrong people | Only people with a write role on Key Vault can change the recipients. A place can leave out technical details | An email can be forwarded, and cannot be taken back. See gap 11 |
| A daily summary is sent twice, or never | The day is claimed before it is sent. Failures are tried again for a little over 2 hours, then logged | When nobody can tell whether it left, it is not sent again |
| Someone uses the "send now" road | It goes through Azure's own management, and needs Contributor or higher on the relay. It only sends to a place that is already in Key Vault | It leaves a line in the history |
| Someone changes the checklist | Only people with a write role on `touchdown-config`. Computers refuse risky changes | They could still change wording, links and the policy |
| Someone changes a policy record | The relay cannot. A retention rule blocks changes and deletion | The rule is unlocked. See gap 1 |
| The live page app is broken into | It cannot read Key Vault or change run status | It can read all records, and change files in the storage the relay also uses. See gap 4 |
| The relay is broken into | It cannot change Intune, change records or send from other mailboxes | It can read device details and webhook links, fake status, and add false records |
| A harmful Touchdown release | Scripts can be signed, and then Windows refuses changed files | Signing is not required. See gap 2 |

## 9. Accepted risks and gaps

These are true of the code today.

| # | Gap | Effect | Fix |
|---|---|---|---|
| 1 | The retention rule on policy records is **unlocked** | Someone with enough rights in Azure can shorten or remove it, then delete records | Decide the number of days, then lock it. **Locking cannot be undone** |
| 2 | Scripts are only signed when you build with `-CertificateThumbprint` | Windows cannot tell whether the files were changed | Require a code signing certificate for production |
| 3 | No log of who opened the live page or a record, who read or changed a Key Vault secret, or who read storage | You could not answer "who looked at this?" from Touchdown. Entra still logs sign-ins | Send those Azure logs to `touchdown-logs` |
| 4 | The relay and the live page share one working storage account, where both are Blob Data Owner | Breaking into the live page could be used against the relay | Give each app its own storage account |
| 5 | Everyone on the live page can open policy records | More people than HR may see a reason for declining | Add roles, such as viewer and record reader |
| 6 | The apps, storage and Key Vault can be reached from the internet | Sign-in and certificates are the only barrier | Private endpoints and network limits. This raises the cost |
| 7 | No outside security test on record | Unknown problems may remain | Test before production |
| 8 | Key Vault purge protection is not set by the template | Someone with enough rights could erase a deleted secret early | Turn it on. This cannot be undone |
| 9 | Each part has one copy in one region | An outage delays news. Computers keep their reports and send them later | Accept, or pay for a second copy |
| 10 | Local logs stay on the computer after Touchdown is finished | Names and policy answers remain, readable by administrators | Uninstall Touchdown, or agree on a clean-up |
| 11 | The daily summary puts a day of personal data in mailboxes | It stays there under your mail rules, not the 30 days or 365 days used in Azure | Send it to one shared mailbox with a retention rule, or use a place without technical details |

## 10. Monitoring and incidents

| To find | Look in |
|---|---|
| Refused computers | `FunctionAppLogs`, search "Refused" |
| A computer over its limits | `FunctionAppLogs`, search "DROPPED" or "HELD BACK" |
| Alerts or history that could not be delivered | The live page shows a count, checked every 15 minutes |
| A daily summary that was not sent, or may not have arrived | `FunctionAppLogs`, search "daily summary". Each one that was sent has a `notification` line in `TouchdownEvents_CL` |
| Everything one computer reported | `TouchdownEvents_CL`, by `DeviceId` or `Serial` |

| If this happens | Do this |
|---|---|
| A computer is stolen or misused | Retire or wipe it in Intune. The relay refuses it within about 10 minutes of it leaving Intune |
| A webhook link leaks | Delete it in Teams or Slack, make a new one, and save it with `Azure\Add-TouchdownAlerts.ps1` |
| The mailbox is misused | Remove the role assignment in Exchange. It can take up to 2 hours to stop |
| The relay is suspect | Stop the relay app. Computers keep their reports. Then remove its roles and Graph permission, and deploy again |
| The live page is suspect | Stop the live page app. Setups are not affected |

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
| The relay's only Graph permission is read-only | Entra, Enterprise applications, the relay's managed identity, Permissions |
| It can send from one mailbox only | Exchange PowerShell: `Test-ServicePrincipalAuthorization -Identity <relay object ID> -Resource <mailbox>`. Try the alert mailbox, then another one |
| Storage keys are off | Both storage accounts, Configuration: storage account key access is disabled |
| The relay cannot change records | Records storage, `policy-records`, Access control: the role is `Touchdown record writer`, with read and add only |
| Retention rule and its state | `policy-records`, Access policy |
| The daily summary goes only to the right people | `Azure\Set-TouchdownWebhook.ps1 -VaultName <vault> -List` shows which places get `daily`. The addresses are in the Key Vault secret `touchdown-webhooks` |
| Only assigned people can open the live page | Entra, `Touchdown live view`, Properties: assignment required is "Yes" |
| The tests pass | `pwsh -File .\Tests\Run-Tests.ps1` |

Everything the template builds is in `Azure\azuredeploy.json`.

## 13. Questions for the review

1. How many days must policy records be protected, and may the rule be locked?
2. Who may read policy records, and who only the setup status?
3. Is a year the right time for history, and what is the rule for people who leave?
4. Must the Azure parts be closed off from the internet?
5. Which code signing certificate will be used?
6. Is the inspection exception for the relay address accepted? Traffic inspection breaks the certificate check.
