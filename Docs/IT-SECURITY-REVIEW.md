# Touchdown: IT Security review

For a reviewer with 15 minutes. It describes version 1.3.1. The details are in [SECURITY-ARCHITECTURE.md](SECURITY-ARCHITECTURE.md).

## 1. What it is, and what it is not

Touchdown shows IT and the new employee how a computer is being set up by Windows Autopilot. It runs in your own Azure subscription. Touchdown sends nothing to its maker, and the setup gives the maker no access.

- It **reads** Intune. It cannot change, wipe or retire a computer, and it does not install apps.
- It can ask the new employee to accept a policy, and keeps a record of the answer. The record is not a digital signature.
- It is not a security product, and a setup does not depend on it. When Touchdown is down, Autopilot goes on.

**Status:** runs in one test tenant, in a real Azure, and was tested there with a real laptop. It is not in production. No penetration test or outside code review is on record.

## 2. Who connects to whom

![The connections between the computer, Azure, Microsoft 365, Teams or Slack and people, with numbers](diagrams/overview.svg)

Each connection starts on the left side of the table and uses TLS on port 443. Print the pictures on their own, in landscape.

| No. | From, to | Proof of identity | What goes over it |
|---|---|---|---|
| 1 | Computer, Intune | Intune's own | The Touchdown script or app. This is normal Intune traffic |
| 2 | Computer, relay | Intune device certificate, sent by SYSTEM | Out: name, email, computer, serial number, progress, log lines, policy answer. The log lines include Windows' own warnings and errors, see [chapter 4](#4-data-and-how-long-it-stays). In: the checklist |
| 3 | Relay, Intune through Microsoft Graph | Managed identity | Device ID out. Computer name, serial number, primary user and group tag back |
| 4 | Relay, Exchange through Microsoft Graph | Managed identity, one mailbox | Alerts and the report, if you use email |
| 5 | Relay, Teams or Slack | The secret webhook link | Alerts, if you use them |
| 6, 11, 16 | Relay, web app and browser, SignalR (optional) | Managed identity. The browser has a ticket, to be used within 5 minutes | The relay sends changes (6). The web app asks for a ticket (11). The browser listens over a secure WebSocket (16) |
| 7 | Relay, work storage | Managed identity | Status of each setup, and the queues for alerts and history |
| 8 | Relay, Key Vault | Managed identity | Reads the webhook links |
| 9 | Relay, Log Analytics | Managed identity | Writes the history. Asks for the approximate place of an internet address |
| 10 | Relay, records storage | Managed identity | Reads the checklist and alert list. Adds policy records |
| 12 | Web app, work storage | Managed identity | Reads setups. Puts a request for a test alert in a queue |
| 13 | Web app, Key Vault | Managed identity | Saves a webhook link. It cannot read one |
| 14 | Both apps, Log Analytics | Azure's own | Messages of the apps, sent by Azure |
| 15 | Web app, records storage | Managed identity | Saves the checklist and lists. Opens policy records for admins |
| 17, 18 | Browser, web app and Entra ID | Microsoft sign-in under your rules, then the access list | Pages and data (17), the sign-in (18) |
| 19 | Records reader, records storage | Microsoft sign-in and an Azure role | Policy records, read only |
| 20 | TV, web app (off by default) | An 8-digit code once, then a cookie. No Microsoft sign-in | The status of computers. User names only if an admin turns them on for that TV. See [the TV](#the-tv-on-the-wall) |

Not in the picture: with `-AppSearch`, which is off by default, the web app reads apps from Intune through Microsoft Graph with its managed identity. An app ID goes out. Names, publishers, pictures and detection rules come back. Also, when the policy is a link to a file, the computer downloads that file to make a fingerprint of it. If you turn on `-TroubleEmail`, Azure Monitor sends an email in three cases: the relay's timer was silent for an hour, the relay refused 20 or more reports in an hour, or an alert could not be sent. With `-CustomDomain` the pages also have a name of your own. The relay never does.

## 3. Identities and rights

| Who | Where | Right | Why |
|---|---|---|---|
| **Relay** | Microsoft Graph | `DeviceManagementManagedDevices.Read.All` | Is this computer in our Intune, and whose is it? |
| | Microsoft Graph | `DeviceManagementServiceConfig.Read.All` | The Autopilot group tag. The permission can read more than that |
| | Exchange | `Application Mail.Send`, one mailbox | Email alerts and the report. Only if you set it up. No app registration and no secret |
| | Work storage | Blob Data Owner, Queue and Table Data Contributor | Runs the app, keeps the status and queues |
| | `touchdown-config`, `touchdown-access` | Blob Data Reader | Checklist and list of alert places |
| | `policy-records` | Own role: read and add | Cannot change or delete a record |
| | Key Vault | Secrets User | Reads the webhook links |
| | Log Analytics | Monitoring Metrics Publisher on one data rule. Own role: run a query | History, and the approximate place |
| **Web app** | Its own storage account | Blob Data Owner | Runs the app, and keeps the list of TVs |
| | Table `Runs`, queue `touchdown-test` | Table Data Reader, Queue Data Message Sender | Shows setups, asks for a test alert |
| | `touchdown-config`, `touchdown-access` | Own role: read, write and add | Configurator. Cannot delete |
| | `policy-records` | Blob Data Reader | An admin opens a record |
| | Key Vault | Own role: set a secret | Saves a link, cannot read it |
| | Microsoft Graph, off by default | `DeviceManagementApps.Read.All` | Admins look up apps in Intune in the Configurator. Only with `-AppSearch`. The permission can read more than that: every app with its settings and install commands, app configurations, app protection policies, which groups get an app, and on which computers and for whom it is installed, for the whole company |
| **Both** | SignalR (optional) | One own role each: send, or make a ticket | Live changes |

Both are managed identities. The web app has no right in Exchange, and none in Graph unless you turn on looking up apps. For people:

- **Viewer:** sees Live, Metrics and Digital signage. Live has names, serial numbers and the approximate location. No policy records.
- **Admin:** the same, and can open policy records and change the checklist, the alerts and the access list.
- **Records reader:** not a Touchdown role. Someone you give Storage Blob Data Reader on `policy-records` in Azure.
- **Who deploys:** needs Owner on the resource group, Privileged Role Administrator and Cloud Application Administrator, only to set up or update. This person becomes the first admin. While a script runs, it can give this person a right on the checklist, the lists, the Key Vault or one queue, and no wider one than it needs. It takes that away at the end. If the script is cut off, the right stays until the next script that needs one, 4 hours later or more. Setup's check reports it.

## 4. Data, and how long it stays

![Which personal data is where, for how long, and who can read it](diagrams/data.svg)

Personal data goes out of your Azure only to the alert places you choose. Alerts have the person and the computer. With technical details on, which is the default, they also have the serial number and **the reason somebody gave for declining a policy**.

**Log lines.** The computer sends every warning, error and critical event Windows wrote about Autopilot, device management, Entra sign-in and device registration. With it go the exact time and up to 1,000 characters of the original text (`raw`).

- **Cleaned on the computer first,** to `***`: email addresses, account names and IDs, VPN names, profile folders, the company's name, domain and ID, passwords, tokens, the values of settings, and web addresses. Of a Microsoft address the server name stays.
- **Stays, for Microsoft support:** error codes and the IDs of a single request.
- **Who sees the original text:** admins and viewers, on Live and in the file from **Download log**. It is not in Log Analytics, alerts, the daily summary or instant updates.
- This lowers the risk. It cannot promise to catch every name.

**After the finish.** When all was right, Touchdown removes itself from the computer and leaves its logs and a small registry note. When an item, an app, a script or BitLocker was still open, its background part stays, as SYSTEM, until that is right or the computer was on for 24 more hours. It then sends only what changed, such as "Zoom finished installing". It keeps asking for a policy answer as long as there is none. The window itself does not open again for anything else.

The approximate location comes from the internet address, and is on by default. Live shows it, and Metrics uses it as the site when a computer has no group tag.

## 5. How computers and people prove who they are

The steps of one setup are in a [picture of their own](diagrams/one-setup.svg).

**Computers.** Azure refuses a call to the relay that has no client certificate. The relay then checks that your Intune certificate authority issued it, and asks Intune whether the device ID is known. It remembers a yes for 10 minutes. It does not look at a revocation list, so Intune is what shuts a computer out. The computer name and serial number come from Intune when it has them. The person's name comes from the report, so a local administrator could fake it.

**People.** Every page asks for a Microsoft sign-in in your tenant, except the three TV addresses below when you turn them on. The person must be assigned to the app in Entra, and be on Touchdown's access list as admin or viewer. Multi-factor sign-in comes from your Conditional Access rules. Touchdown does not add its own.

**Services.** The apps use managed identities. Storage keys are off. The webhook links are the only secrets of Touchdown that open something outside it, and they are in Key Vault.

### The TV on the wall

**Off by default.** With `-WallTv`, or a yes in Setup, three addresses open without a Microsoft sign-in: `/tv` (a page without data), `/tv-code` and `/tv-data`. After each deployment the script checks from outside that nothing else is open. If it is not certain, it turns this off again.

- **The code:** an admin makes 8 digits for one TV. They work once, for 24 hours or 1 hour. At most 5 codes wait at the same time.
- **What a TV sees:** what the admin chose for it: computers by name or by serial number with how far they are, or only four counters. Of all sites or of one. Serial numbers is the first choice. A TV for one site always shows that site, also with a single computer.
- **Names of people:** off for every TV. An admin can turn them on for one TV. Then everybody who can see that screen can read who gets which computer. Only the user name is sent, and each change is in the log with who and when.
- **What it cannot see:** email addresses, policy answers, models, locations, logs or records. A computer name with the user name or a part of it is replaced by the serial number. Nicknames and initials are not recognized, so take computer names only when they never say who uses them. The cookie opens no other address and never counts as a person.
- **Guessing:** 5 tries an hour for one internet address, and 20 an hour for everybody together. The chance to guess a code while it works is about 1 in 200,000, or 1 in 40,000 when five codes wait. When a limit is reached, the places that get "Setup failed" get one alert, at most once a day.
- **The end:** 1, 7, 30, 90 or 365 days after the TV was added, as the admin chose, or 90 days after it was last used. The server checks it with every request. An admin can extend or remove a TV, and it stops within a minute. Before going back to an older version, remove the TVs or turn the page off: the older one ignores the end date.
- **What is kept:** the name of the TV, what it shows, who added it, when its access ends, when it was last seen, and fingerprints of the code, the cookie and the internet addresses that tried a code this hour.

## 6. When a part is attacked or fails

| What happens | Effect | What limits it, and what to do |
|---|---|---|
| A new computer is misused | False reports about that computer only | Daily limits. Retire it in Intune, and it is refused within about 10 minutes |
| A viewer's account is stolen | Names, serial numbers and locations can be read | Take the person off the access list (works within 30 seconds), revoke the sessions |
| An admin's account is stolen | Records can be read. False text or links can be shown on new computers. Alerts can go outside the company | Conditional Access, few admins, `linkSites`. Put back an older version in the Configurator, and check all alert places |
| The relay is broken into | It can read setups, records, webhook links and Intune device data, send from one mailbox, and add false records | It cannot change old records or Intune. Stop the app, and replace the links |
| The web app is broken into | It can read setups and records, change the checklist and lists, and write over links | It cannot read links or change Intune. With `-AppSearch` it can read everything about apps in Intune, also install commands. Stop the app. Setups go on |
| A webhook link leaks | Anyone can post in that channel | Delete it in Teams or Slack first, then save a new one |
| Somebody guesses a TV code, or copies the cookie of a TV | They see what that TV shows, until its access ends | The limits above. Remove the TV, or turn it off with `-WallTv:$false` |
| A stranger uses up the 20 tries | Nobody can add a TV in that hour. Nothing else is affected | Try again in the next hour |
| Azure is down, or starts the relay again | Live stands still and alerts come late | Nothing is lost. Computers keep their reports and try again at least every 5 minutes. See below |
| Teams, Slack or email is down or busy | Alerts come late | They wait for up to 6 days. One that is refused 8 times is put aside for up to 7 days, and Live says so |

**While the relay is away.** Azure can move both apps to another server at any time, without a change by you. Each part runs once, so the relay is then away for some minutes: about 7 in one test, when a first start was broken off. Since 1.3.1 a start gets 10 minutes instead of under 4. In that time:

- A setup goes on. The checklist and the policy work without the relay.
- A computer keeps its reports on its disk, in order, and sends them when the relay answers. It gives up 7 days after the result, with the computer on for 48 hours of them, and never while a policy answer is unsent.
- Alerts that were already in the queue wait there. Others are made when the report arrives. So they come late, and "No contact" is not sent in the first turn after the relay was away.
- `-Check` warns for 7 days when Azure broke off a start.

## 7. What you have to decide or do

1. Who is admin and who is viewer? Admins can read records and change what new people see.
2. Put the app "Touchdown live view" under your Conditional Access rules, with multi-factor sign-in.
3. How long must policy records stay? The 365-day rule is **not locked**. An Azure owner can shorten or remove it until you lock it, and locking cannot be undone. After that time nothing deletes the records for you.
4. Are 30 days for finished setups and 365 days for history right for you?
5. Show the approximate location? `-ImagedAt:$false` turns it off.
6. Show technical details in alerts? This also decides on the reason for declining.
7. Which websites may the checklist link to? Setup asks this and fills in `linkSites`. After the answer `any`, every https site is allowed.
8. Will you sign the scripts? It is recommended for production, not required. Without your certificate they are not signed.
9. Leave the relay's address out of TLS inspection. Inspection breaks the certificate check.
10. Do you want any of these? All are off by default:
    - `-WallTv`: the TV, with three addresses that open without a Microsoft sign-in.
    - `-AppSearch`: admins pick apps from Intune in the Configurator. The web app can then read all apps in Intune. Take passwords out of install commands first.
    - `-TroubleEmail`: the email about trouble, about $1.50 a month.
    - `-RecordsLock`: a delete lock on the container with policy records. Nobody can delete the container by accident, and Touchdown cannot be removed until the lock is off.
    - `-CustomDomain`: a name of your own for the pages, with two DNS records (CNAME and TXT). Delete both when you stop using the name. A CNAME that points at nothing can be taken over.

## 8. Known limits

- The apps, storage and Key Vault can be reached from the internet. Sign-in and certificates protect them, not a closed network.
- One admin can publish a change. Nobody else has to approve it.
- There is no log of who looked at Live, or who read storage directly. Opened records and changes in the Configurator are logged, in a log that is kept 30 days by default.
- A person who is removed in Entra keeps access until the open sign-in ends. Removal from the access list is faster.
- The relay keeps a small row for each computer with its device ID and daily counts. Nothing removes it.
- On the computer, logs, a registry note and the person's progress file stay after Touchdown is done. Uninstalling leaves the progress file and the Windows event log.
- With the TV turned on, a mistake in those three addresses could open more, because they are in the same app as Live and the Configurator.
- Key Vault has no purge protection. A removed webhook link stays there as an older version. Each part runs once, in one region.

The full list, with what can be done, is in chapter 9 of [SECURITY-ARCHITECTURE.md](SECURITY-ARCHITECTURE.md#9-accepted-risks-and-gaps).

## 9. Check it yourself

Nothing here changes a setting. Everything that gets built is in [azuredeploy.json](../Azure/azuredeploy.json). Replace `<group>`, `<suffix>` and `<object id>`.

| Claim | How |
|---|---|
| The relay wants a certificate | `curl.exe -i -X POST https://touchdown-relay-<suffix>.azurewebsites.net/events` must give 403 |
| Pages want a sign-in | Open `https://touchdown-live-<suffix>.azurewebsites.net/live` in a private window |
| Only the TV addresses open without a sign-in, or none | Azure portal, web app, Authentication: `excludedPaths` is empty, or has only `/tv`, `/tv-code` and `/tv-data` |
| Azure rights are as in chapter 3 | `az role assignment list --all --assignee <object id> -o table`, for the identity of each app |
| Graph rights are read only | Entra, Enterprise applications, the managed identity of the relay and of the web app, Permissions. The web app has none, or only the one for apps |
| It sends from one mailbox only | Exchange: `Test-ServicePrincipalAuthorization -Identity <object id> -Resource <mailbox>`, for the alert mailbox and another one |
| Storage keys are off | `az storage account list -g <group> --query "[].[name, allowSharedKeyAccess]" -o table` gives False for all three |
| Records are protected | Azure portal, storage `touchdownrec<suffix>`, container `policy-records`, Access policy. It shows the days, and whether the rule is locked |
| Only assigned people get in | Entra, Enterprise applications, Touchdown live view, Properties: assignment required is Yes |
| All of it at once | `.\Start-TouchdownSetup.ps1 -Check` looks at 16 things. It may ask to give your account the right to read the lists while it runs |
