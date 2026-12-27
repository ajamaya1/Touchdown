# Getting the audit log to a security team

Build Microsoft Sentinel first: Touchdown already writes to Log Analytics, which Sentinel reads, so there is no new service and no stored password. Put audit events in their own small table, `TouchdownAudit_CL`, using the column names from Microsoft's ASIM format, and keep checklist progress and health readings out of it. Add Azure Event Hubs second, because one feed then serves Splunk, Elastic and most other tools, and fix the four delivery problems in section 1 before calling any of this an audit log.

A SIEM is the tool a security team uses to collect logs and raise alerts. Checked on 26 December 2026 against the code in this folder and the pages linked below. Nothing in Azure was queried or changed. The alert rules have not been run.

## 1. What is wrong today

These come from reading the code. The first was also measured.

| Problem | Why it matters | Fix |
|---|---|---|
| **Long runs can get stuck.** Each Teams or Slack message put on the queue carries the whole run, log lines included (`Invoke-TdIngest`). A queue message can be [64 KiB at most](https://learn.microsoft.com/en-us/rest/api/storageservices/put-message). In a local test with typical health lines it reached 63.5 KiB at 225 lines and 70.5 KiB at 250. | History is queued first, then the oversized message should be refused, then the run is never saved. The device would get "try again" and send the same events again, adding repeat rows each time. "Completed" and "accepted" come late in a run, so they are the likeliest to hit this. It needs at least one channel set up. | Leave `LogJson*` and `SetupLogJson*` out of the message. |
| **History can be lost quietly.** After 8 failed tries (`host.json`) a message moves to a [`-poison` queue](https://learn.microsoft.com/en-us/azure/azure-functions/functions-bindings-storage-queue-trigger). Nothing watches it. | An acceptance could be missing with no warning. Queue messages also expire after 7 days by default. | Alert on that queue, and save audit events to storage first. |
| **Refused reports are deleted.** If the relay answers 400, the device removes those events (`Send-TdQueue`). | The only trace is a file on the device. | Record the refusal at the relay. |
| **The person's name is not checked.** The relay asks Intune for the device's user but never uses the answer. `UserName` is whatever the device sent. | The certificate proves the computer, not the person. | Record both names and whether they match. A mismatch is not proof of wrongdoing: shared computers are normal. |

## 2. Where to send it

| Order | Destination | How it would work | Catch |
|---|---|---|---|
| 1 | **Microsoft Sentinel** | The relay sends audit rows through the [Logs Ingestion API](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/logs-ingestion-api-overview) it already uses, with its managed identity. | [Sentinel charges by the data in its Analytics tier](https://learn.microsoft.com/en-us/azure/sentinel/billing). Do not turn it on for `touchdown-logs`, which also holds health lines and app logs. |
| 2 | **Event Hubs** | A [data export rule](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/logs-data-export) copies `TouchdownAudit_CL` to an event hub. No relay code. | Export copies the whole table with no filter, which is another reason for a separate table. It must be in the same region. After 12 hours of failure the data is dropped, and retries can create repeats. |
| 3 | **Splunk** | Best through Event Hubs, using Splunk's [Microsoft Cloud Services add-on](https://docs.splunk.com/Documentation/AddOns/latest/MSCloudServices/Configureeventhubs). Otherwise straight to its [HTTP Event Collector](https://help.splunk.com/en/splunk-enterprise/get-started/get-data-in/10.6/get-data-with-http-event-collector/format-events-for-http-event-collector). | The collector needs a token, kept in Key Vault. Delivery receipts are [supported in Splunk Enterprise, but the page is unclear about Splunk Cloud](https://help.splunk.com/en/splunk-enterprise/get-started/get-data-in/10.0/get-data-with-http-event-collector/about-http-event-collector-indexer-acknowledgment). |
| 4 | **Elastic** | Event Hubs with the [Custom Azure Logs integration](https://www.elastic.co/docs/reference/integrations/azure_logs). | That integration is still a preview (0.7.0) and needs a storage account to track its place. |
| 5 | **Wazuh** | Nothing to build. Wazuh's Azure module can [run a query on the workspace](https://documentation.wazuh.com/current/cloud-security/azure/platform-and-services/log-analytics.html). | It runs once a day by default, and the customer has to store an app password on their Wazuh server. They also write their own rules. |
| 6 | **Signed HTTPS** | For anything else, the relay posts JSON to an address the customer gives. | We own retries, signing keys and support. Build it only when someone asks. |

**Sentinel setup.** Make the destination workspace a setting.

- No Sentinel: `TouchdownAudit_CL` lives in `touchdown-logs`. Azure Monitor alerts can still run the rules.
- Has Sentinel: only the audit rows go to the security team's workspace. The data collection rule must be [in the same region as that workspace](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/logs-ingestion-api-overview).
- Each organization runs its own copy in its own tenant, so audit rows never pass through ours.

Have the relay pick out audit rows rather than filtering in Azure. Without Sentinel, [filtering out more than half of the incoming data is charged](https://learn.microsoft.com/en-us/azure/azure-monitor/data-collection/data-collection-transformations).

Sentinel moves fully to the Defender portal [after 31 March 2027](https://learn.microsoft.com/en-us/azure/sentinel/billing), and Microsoft now recommends [custom detections](https://learn.microsoft.com/en-us/azure/sentinel/ingestion-delay) for new rules. Write the setup guide for that portal.

**If signed HTTPS is built:** sign the time and the exact body with HMAC-SHA256, using one key per customer in Key Vault. Send the event ID and time as headers. The receiver rejects a bad signature or anything over 5 minutes old, and ignores IDs it has already seen. Each retry gets a fresh time and signature but keeps its ID. Allow https only, block private network addresses, and do not follow redirects.

## 3. One format

| Format | Good | Not so good |
|---|---|---|
| [ASIM](https://learn.microsoft.com/en-us/azure/sentinel/normalization-schema-audit) (Microsoft) | Native to Sentinel. Its Audit Event layout has who, what, old value and new value. | Microsoft only. No value for "accepted a policy". |
| [OCSF](https://schema.ocsf.io/1.10.0/classes/entity_management) (open standard, 1.10.0) | Not tied to one vendor. | Needs translating for Sentinel. No exact fit for a policy decision. |
| [ECS](https://www.elastic.co/docs/reference/ecs/ecs-event) (Elastic) | Simple, native to Elastic. | Needs translating for Sentinel. Categories are broad. |

**Pick ASIM, Audit Event version 1.0.0.** It fits the first destination without translation, and its fields are easy to rename for the other two.

Use our own table with ASIM column names, not Microsoft's [`ASimAuditEventLogs`](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/asimauditeventlogs). That table accepts data from the same API, but is listed as part of Sentinel's solution, and ours has to work without Sentinel. A short saved function then adds Touchdown to `imAuditEvent`. Touchdown is not on Microsoft's [vendor and product list](https://learn.microsoft.com/en-us/azure/sentinel/normalization-common-fields), so ask them for a name if we ever publish it.

### Columns in every audit row

| Column | Value |
|---|---|
| `TimeGenerated` | When the relay received it |
| `EventStartTime`, `EventEndTime` | When it happened, by the device or site clock |
| `EventOriginalUid` | Our event ID (section 5) |
| `EventCount`, `EventSchema`, `EventSchemaVersion` | `1`, `AuditEvent`, `1.0.0` |
| `EventVendor`, `EventProduct`, `EventProductVersion` | `Touchdown`, `Touchdown`, app version |
| `EventType`, `Operation`, `EventResult` | From the tables below |
| `EventOriginalType` | Touchdown's own event name |
| `ActorUsername`, `ActorUsernameType`, `ActorUserId`, `ActorUserIdType` | The person. For site events, the Entra object ID |
| `Object`, `ObjectId`, `ObjectType`, `OriginalObjectType` | Policy, record, checklist or setting |
| `OldValue`, `NewValue` | Fingerprints, not full contents |
| `Dvc`, `DvcHostname`, `DvcId`, `DvcIdType` | The computer and its Intune ID (`Other`). For site events, `Dvc` is `Touchdown` |
| `SrcIpAddr` | Site events only |
| `EventReportUrl` | Link to the record |
| `AdditionalFields` | `RunId`, `Seq`, `Serial`, `RecordId`, `Sha256`, `Mode`, `OpenedUtc`, `TimesDeclined`, `IntuneUser`, `UserMatches`, `RowHash` |

### Every event Touchdown has now

"Audit" goes to `TouchdownAudit_CL`. "Progress" stays only in `TouchdownEvents_CL`. The ASIM column for progress events is there for anyone who chooses to send them.

| Touchdown event | Goes to | ASIM `EventType` / `Operation` | `EventResult` |
|---|---|---|---|
| `accepted` | **Audit** | `Create` / `PolicyAccepted` | Success |
| `declined` (next version) | **Audit** | `Create` / `PolicyDeclined` | Success: the answer was recorded. Declining is not a failure |
| `setup` | Progress | `Initialize` / `SetupStarted` | Success |
| `started` | Progress | `Start` / `ChecklistStarted` | Success |
| `completed` | Progress, optional audit | `Stop` / `ChecklistCompleted` | Success |
| `failed` | Progress, optional audit | `Stop` / `ChecklistFailed` | Failure |
| `overdue` | Progress | `Other` / `ChecklistOverdue` | Partial |
| `check` | Progress | `Other` / `ItemChecked` | ok = Success, late = Failure, waiting = NA |
| `paused` | Progress | `Stop` / `WindowClosed` | NA |
| `resumed` | Progress | `Start` / `ChecklistResumed` | NA |
| `policy` (opened the link) | Progress. The time is copied into the decision | `Read` / `PolicyOpened` | Success |
| `ticked` | Progress | `Set` / `PolicyBoxChecked` | Success |
| `unticked` | Progress | `Clear` / `PolicyBoxUnchecked` | Success |
| `done` | Progress | `Stop` / `WindowFinished` | Success |
| `info` (apps, scripts, health readings) | Progress, never audit | `Other` / `Information` | NA |
| `notification` (written by the relay) | Progress | `Execute` / `MessageSent` | Success |

Only on the device today, in `touchdown-audit.jsonl`:

| Device entry | Goes to | ASIM | `EventResult` |
|---|---|---|---|
| `ignored` (bad note in the drop folder, or a run belonging to someone else) | **Audit**, new | `Other` / `NoteRejected` | Failure |
| `refused` | **Audit**, recorded by the relay instead | `Other` / `ReportRejected` | Failure |
| `sent`, `send-delayed`, `waiting`, `cleanup` | Stays on the device | None | None |

### Translating for other tools

| Audit event | OCSF class and activity | ECS |
|---|---|---|
| Policy accepted or declined | Entity Management 3004, Create | `event.action: policy-accepted` or `policy-declined`. Leave category empty, since none fits |
| Checklist or setting changed | Entity Management 3004, Update | `category: configuration`, `type: change` |
| Record viewed or downloaded | [Web Resources Activity 6001](https://schema.ocsf.io/1.10.0/classes/web_resources_activity), Read or Export | `category: web`, `type: access` |
| Site sign-in | Authentication 3002 | `category: authentication`, `type: start` |

For all: `EventOriginalUid` becomes `metadata.uid` or `event.id`, and `EventStartTime` becomes `time` or `@timestamp`. For Splunk, use the same JSON as `event`, with `sourcetype` set to `touchdown:audit`.

## 4. Audit events to add

| Event | Where it stands today | How to record it |
|---|---|---|
| Policy declined | Planned in the shared rules | Relay |
| Full acceptance details | `Detail` holds only the first 300 characters. No fingerprint or record number | Relay, from the new `policy` fields |
| Checklist changed | The online checklist is not built yet | Whatever saves it records who, old fingerprint and new fingerprint. Also turn on storage logs to catch direct edits |
| Checklist served to a device | Not recorded | Relay, only when the fingerprint changes for that device. Otherwise it is noise |
| Record viewed or downloaded | Records are not built yet | The site writes the row before it sends the file. No row, no file |
| Live log opened or fully downloaded (`log`, `all=1`) | Not recorded, though the log names a person | Live site, once per person, run and hour, plus every full download |
| Sign-in to the site, worked or refused | Not in our workspace | Send Entra's [`SigninLogs`](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/signinlogs). It has the person, app, address and result. Do not copy these into our table |
| Someone given or losing access to the site | Not collected | Entra audit logs |
| Teams or Slack channel added, changed, tested or removed | Not recorded by Touchdown | [Key Vault logs](https://learn.microsoft.com/en-us/azure/key-vault/general/logging) (`SecretSet`) show who. They do not show which channel, so the script should also record the name, never the address |
| Relay, site, retention or permission changed | Not collected | Azure Activity log |
| Audit rows deleted | Not collected | Azure Activity log |
| Device refused by the relay | A plain warning in `FunctionAppLogs`, kept 30 days | Audit row with the reason and device ID if known. Group repeats so a flood cannot run up the bill |
| Name does not match Intune | Not noticed | Relay |
| Audit delivery failed | Not noticed | Alert on the poison queue |

Easy win: the live site already receives the signed-in person in the `X-MS-CLIENT-PRINCIPAL-ID` and `-NAME` headers. [Outside callers cannot set these](https://learn.microsoft.com/en-us/azure/app-service/configure-authentication-user-identities) while sign-in is on.

Settings missing from `azuredeploy.json`: logs from Key Vault and blob storage, plus the Activity log and Entra logs, which are set outside this template. All of them can include personal data.

## 5. Can the record be trusted?

**What protects it now.** Log Analytics [only adds rows, but they can still be deleted](https://learn.microsoft.com/en-us/azure/azure-monitor/fundamentals/best-practices-security). A Log Analytics Contributor can [delete chosen rows](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/delete-log-data). The Activity log shows who asked and which table, but not how many rows. So Log Analytics alone is not proof.

**What to add, in order:**

1. **A copy nobody can change.** Before queuing, the relay writes each audit row to its own file in a separate storage container with a [retention rule](https://learn.microsoft.com/en-us/azure/storage/blobs/immutable-storage-overview).
2. **A fingerprint per row.** `RowHash` is the SHA-256 of the row's contents in a fixed order.
3. **A signed daily list.** Once a day, list that day's event IDs and fingerprints, include the previous day's list fingerprint, and sign it with a Key Vault key that cannot be exported. Save it in the same container. A changed or missing row, or a missing day, then shows up when someone compares.
4. **A lock on the workspace.** It blocks deletes and retention changes, but an owner can remove it, so also alert on that.

**The limits.** This shows that a record has not changed since the relay received it. It does not show that the device told the truth. Someone able to change the relay's code could still create false new records, so keep that group small.

**Retention rule warning.** Microsoft's pages disagree about unlocked rules. The overview says they block deletes, while the [container page](https://learn.microsoft.com/en-us/azure/storage/blobs/immutable-container-level-worm-policies) says they give no delete protection. Test with an unlocked rule as decided, but do not call it tamper-proof. Both apps also have full blob rights on the storage account today. Put records in a separate account where the relay can only add and the site can only read.

### Time

- The relay sets `TimeGenerated`, so it is the time to trust and to search by.
- `EventTime` comes from the device, whose clock can be wrong during setup. Show both times, and call the device's one "device time".
- Proposed addition to the contract: the device sends an optional `sentUtc` with each report. The gap from the relay's clock shows how far off the device is. Save the gap, and never rewrite the original time.
- Azure [replaces a `TimeGenerated` more than 2 days old or 1 day ahead](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/data-ingestion-time). Using the relay's time avoids this. Never put device time there.

### Late or repeated events

Expect both: devices go offline, and every step here retries.

- **Event ID:** SHA-256 of `DeviceId|RunId|Seq|EventType` for device events, and a new GUID, made once, for site events. A retry gets the same ID.
- **Storage** refuses a second file with the same ID, so the locked copy has no repeats. "Already exists" counts as success, and the relay still queues the row in case the last try stopped halfway.
- **Log Analytics** does not remove repeats for us. Remove them when reading:

```kql
TouchdownEvents_CL
| where isnotnull(Seq)
| summarize arg_min(TimeGenerated, *) by DeviceId, RunId, Seq, EventType
```

- **Alert rules** should choose rows by [`ingestion_time()`](https://learn.microsoft.com/en-us/azure/sentinel/ingestion-delay), so late rows are not missed.

### How long to keep it

| Data | Suggested | Now |
|---|---|---|
| Audit rows | 1 year searchable. Longer only if a policy asks for it ([up to 12 years](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/data-retention-configure)) | No such table |
| Acceptance records | Set by HR or legal | Not built |
| Progress and health | 90 days | 365 days |
| App logs, including refusals | 90 days | 30 days |

### Personal data

Audit rows hold a name, email, device, serial number and sometimes an address.

- Never send the **decline reason** to the SIEM. It is free text and may be sensitive. Send only whether one was given, and keep the text in the record.
- Do not send policy wording, log lines or health readings. Send the fingerprint and a link.
- Give read access to `TouchdownAudit_CL` separately from the rest.
- **A locked record cannot be erased early**, even if the person asks. Agree the period with HR or legal before locking, and keep names out of file names.
- Microsoft offers [delete and purge tools](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/personal-data-mgmt) for Log Analytics. Purging can take up to 30 days. Copies in other SIEMs must be handled there.

## 6. Alert rules

Rules 1 to 3 use tables and columns that exist today. Rule 4 needs the Activity log sent to the workspace. Run each one every hour. Look back 14 days for rules 1 and 2, and 1 day for rules 3 and 4.

**1. Accepted a policy without opening it** (medium)

```kql
let Opened = TouchdownEvents_CL
    | where TimeGenerated > ago(14d) and EventType == "policy"
    | distinct DeviceId, RunId;
TouchdownEvents_CL
| where TimeGenerated > ago(14d) and ingestion_time() > ago(1h)
| where EventType == "accepted"
| where Detail startswith "Did not open the policy" or Detail startswith "Opened the policy"
| join kind=leftanti Opened on DeviceId, RunId
| summarize arg_min(TimeGenerated, *) by DeviceId, RunId, Seq
| project TimeGenerated, EventTime, UserName, DeviceName, Serial, RunId, Detail
```

The box stays off until the link is opened, so this should not happen. It means a faulty client, a note written by hand, or a lost event. Policies with no link are skipped. An opening more than 14 days earlier gives a false alarm. When the new `policy` fields arrive, use `openedUtc` instead.

**2. Events missing from a run** (medium)

```kql
TouchdownEvents_CL
| where TimeGenerated > ago(14d) and isnotnull(Seq)
| summarize FirstSeq = min(Seq), LastSeq = max(Seq), Received = dcount(Seq, 4),
            LastRow = max(TimeGenerated), Accepted = countif(EventType == "accepted")
    by DeviceId, RunId, DeviceName, Serial
| where FirstSeq == 1 and LastRow between (ago(3h) .. ago(2h))
| extend Missing = LastSeq - Received
| where Missing > 0
| project LastRow, DeviceName, Serial, RunId, LastSeq, Received, Missing, Accepted
```

The device numbers every event, so a gap means a refused report, a failed save or a deletion. It waits 2 hours for late rows. It cannot see rows missing from the end of a run. A computer renamed during a run is skipped or can give a false alarm, because it is counted under two names.

**3. Devices the relay turned away** (high if the device is not ours, otherwise low)

```kql
FunctionAppLogs
| where TimeGenerated > ago(1d) and ingestion_time() > ago(1h)
| where AppName startswith "touchdown-relay-" and Message has "Refused"
| extend UnknownDevice = extract(@"([0-9a-fA-F-]{36}) is not in this tenant", 1, Message)
| extend Kind = iff(isnotempty(UnknownDevice), "Valid certificate, device not in our Intune", "Certificate not accepted")
| summarize Times = count(), First = min(TimeGenerated), Last = max(TimeGenerated), Example = take_any(Message)
    by Kind, UnknownDevice
| where isnotempty(UnknownDevice) or Times >= 20
```

A device recently removed from Intune also triggers this. Adjust 20 after a few weeks of real use. Requests with no certificate at all may be stopped by Azure before our code sees them.

**4. Someone touched the audit trail** (high)

```kql
AzureActivity
| where TimeGenerated > ago(1d) and ingestion_time() > ago(1h)
| where ResourceGroup =~ "rg-touchdown"
| where OperationNameValue in~ (
    "Microsoft.OperationalInsights/workspaces/tables/deleteData/action",
    "Microsoft.OperationalInsights/workspaces/purge/action",
    "Microsoft.OperationalInsights/workspaces/tables/write",
    "Microsoft.OperationalInsights/workspaces/tables/delete",
    "Microsoft.OperationalInsights/workspaces/delete",
    "Microsoft.OperationalInsights/workspaces/dataExports/delete",
    "Microsoft.Insights/dataCollectionRules/write",
    "Microsoft.Insights/dataCollectionRules/delete",
    "Microsoft.Insights/diagnosticSettings/delete",
    "Microsoft.Authorization/locks/delete",
    "Microsoft.Storage/storageAccounts/blobServices/containers/immutabilityPolicies/write",
    "Microsoft.Storage/storageAccounts/blobServices/containers/immutabilityPolicies/delete")
| summarize First = min(TimeGenerated), Results = make_set(ActivityStatusValue, 10)
    by CorrelationId, Caller, CallerIpAddress, OperationNameValue, _ResourceId
```

A normal deployment triggers this too, so match it to planned work. Failed tries are included on purpose. Change the resource group name if yours differs.

## 7. Build order

1. Fix the four problems in section 1.
2. Add `TouchdownAudit_CL`, event IDs, and the accepted, declined and refused rows.
3. Add the locked copy, then record views, downloads and checklist changes as those features are built.
4. Add the missing Azure and Entra logs, the four rules and a Sentinel setup page.
5. Add the signed daily list.
6. Add Event Hubs. Add direct Splunk or signed HTTPS only when someone needs it.

**Tests to write:** a 300-line run still sends its message; the same report twice makes one stored audit file; no decline reason or health line reaches the audit table; no record opens unless its audit row was saved.

## 8. Not confirmed

- The rules need a run against real data. The exact text of the relay's warnings in `FunctionAppLogs`, and the operation names in rule 4, come from the code and from knowledge of Azure, not from live logs.
- The oversized message was measured locally. Azure's refusal is documented, but was not triggered.
- Whether `ASimAuditEventLogs` works in a workspace without Sentinel.
- Whether exporting Entra sign-in logs needs a paid Entra license.
- Whether Azure's built-in site sign-in log (`AppServiceAuthenticationLogs`) works for our Linux apps. Its [listed columns](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/appserviceauthenticationlogs) have no field for the person, so `SigninLogs` is better either way.
- Splunk Cloud's support for delivery receipts, and how the exported rows look when they arrive in Splunk or Elastic.
- Whether Elastic rejects a repeated event ID in every case. Its [page](https://www.elastic.co/docs/manage-data/data-store/data-streams/use-data-stream) does not say.
- Whether current Wazuh versions accept events sent straight to them. No official page was found.
- Prices were not compared.
