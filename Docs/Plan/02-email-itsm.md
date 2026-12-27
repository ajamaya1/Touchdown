# Email and tickets

Send email with Microsoft Graph from one shared mailbox, using the relay's own identity and an Exchange rule that lets it send from that mailbox only. Open tickets through one small connector shape, and build the ServiceNow connector first, using its Table API on the incident table. Build the signed webhook second, to cover every other tool until Jira Service Management, Freshservice and Zendesk get their own small adapters.

Checked on 26 December 2026. Nothing was created, sent or changed. The ServiceNow, Jira, Freshservice and Zendesk parts come from reading documentation and have not been tried on a live system. Numbers in brackets, like [3], point to the sources at the end.

## Fix this first

The relay puts the whole run, including its log, into every Teams or Slack message it queues. A queue message can be at most 64 KiB [1].

I measured this offline with the relay's own functions and made-up log lines of 80 characters:

| Log lines in the run | Size of the queued message |
|---|---|
| 100 | 29 KiB |
| 200 | 58 KiB |
| 300 | 86 KiB (too big) |
| 1,000 (the most kept) | 273 KiB (too big) |

From reading the code, this is what happens when a message is too big: the queue refuses it, the relay answers "try again later", the live status is not saved, and the device sends the same report again. Failed and overdue runs tend to have the longest logs, so they are the most likely to be hit. The copy being tested has the same code.

**Fix:** queue only the message fields listed below, never the log columns. Email and tickets depend on this fix.

## 1. Email

### The choices

| | Graph, shared mailbox | Azure Communication Services Email | SMTP |
|---|---|---|---|
| **Verdict** | **Use this** | Do not start on it | Do not use |
| **Permission** | `Application Mail.Send` in Exchange, limited to one mailbox [2] | A role on a new Azure resource | A mailbox password, or `Application SMTP.SendAsApp` in Exchange [2] |
| **Secret to keep** | None | None if it uses the relay's identity | A password, unless modern sign-in is used |
| **Cost** | No extra licence for a shared mailbox up to 50 GB [3] | $0.00025 per email plus $0.00012 per MB, as an example price [4] | Same mailbox as Graph |
| **Limits** | 30 messages a minute and 10,000 recipients a day per mailbox [3]. Four requests at once per mailbox [5] | Own domain: 30 a minute, 100 an hour. Microsoft's domain: 5 a minute, 10 an hour [6] | Same mailbox limits as Graph |
| **Spam handling** | Uses the company's own domain and mail reputation | A new sender that has to build up its reputation [6] | Same as Graph |
| **Set-up effort** | Small: one mailbox, four Exchange commands | Medium: new resource, domain records, warm-up | Medium: more code for no gain |
| **Future** | No retirement notice found | **Ends 30 September 2028** [7] | Password sign-in is off by default for existing tenants from the end of January 2027. A final end date is due in the second half of 2027 [8] |

**Azure Communication Services.** Microsoft's own pages disagree about new use. The limits page says new resources made on or after 23 October 2026 cannot use retiring services [6]. The retirement guide says new email resources are still possible for now, but advises against it [7]. Either way, it is the wrong place to start.

**High Volume Email.** This is Microsoft's option for large amounts of internal mail. It costs $0.000042 per recipient, has no rate limit, cannot send outside the company, and uses SMTP [9]. Consider it only if Touchdown outgrows 30 messages a minute.

### How the one-mailbox limit works

Exchange can give an app a role that covers only chosen mailboxes. This replaces the older Application Access Policies [2].

**Do not also approve `Mail.Send` in Entra.** The two permissions add together, so an Entra approval would let the relay send as anyone in the company [2].

An Exchange administrator in the Organization Management role group runs this once. The names are examples.

```powershell
# IDs come from Enterprise applications in Entra, not App registrations
New-ServicePrincipal -AppId <relay application ID> -ObjectId <relay object ID> -DisplayName 'Touchdown relay'

# Must return exactly one mailbox before going on
Get-Mailbox -Filter "Alias -eq 'touchdown-notify'"

New-ManagementScope -Name 'Touchdown mailbox only' -RecipientRestrictionFilter "Alias -eq 'touchdown-notify'"
New-ManagementRoleAssignment -App <relay object ID> -Role 'Application Mail.Send' -CustomResourceScope 'Touchdown mailbox only'

# Check: the first must say InScope True, the second False
Test-ServicePrincipalAuthorization -Identity <relay object ID> -Resource touchdown-notify@contoso.com
Test-ServicePrincipalAuthorization -Identity <relay object ID> -Resource someone.else@contoso.com
```

- The relay's object ID is already an output of the Azure template (`relayPrincipalId`).
- A change can take 30 minutes to 2 hours to work. The test command skips that wait [2].
- The test command does not see permissions given in Entra [2]. Also try a real send from a second test mailbox and expect it to be refused.
- The limit follows the mailbox alias. Anyone who can change aliases could move it, so repeat the check after mailbox changes.

### Example send

```http
POST https://graph.microsoft.com/v1.0/users/touchdown-notify@contoso.com/sendMail
Authorization: Bearer <token from the relay's managed identity>
Content-Type: application/json

{
  "message": {
    "subject": "Touchdown needs attention: LAPTOP-042",
    "body": { "contentType": "HTML", "content": "<p>Company Portal did not install.</p>" },
    "toRecipients": [ { "emailAddress": { "address": "servicedesk@contoso.com" } } ]
  },
  "saveToSentItems": true
}
```

`202 Accepted` means Exchange took the message. It does not mean it was delivered [10]. "Could not deliver" replies go to the shared mailbox, so someone must look at it [11].

### Email rules

- **Who gets it:** only addresses an administrator has set up. Never use an address sent by a device as the recipient. If the person should get a copy, use the address on the Intune record.
- **HR messages:** a separate template with no error codes, logs, serial number or network details.
- **Text from devices:** make it safe for HTML, and remove line breaks from subjects.
- **Repeats:** Graph has no "do not send twice" key that I could find. If the answer is lost, one repeat email is possible.
- **Speed:** send no more than four at once and slow down when Graph answers 429. The relay currently handles eight or more queue messages at a time.
- **Clean-up:** the mailbox holds names and serial numbers, so set a retention rule, for example 90 days.

### Keeping mail out of junk

Send from the company's own domain with SPF, DKIM and DMARC in place. Microsoft does not sign mail from a custom domain with DKIM until someone sets it up [12]. Avoid an `onmicrosoft.com` sender: those are limited to 100 outside recipients a day for the whole company [3].

## 2. Tickets

### ServiceNow: which way in

| | Table API | Import Set | Event Management |
|---|---|---|---|
| **What it does** | Creates and updates the incident directly [13] | Puts a row in a holding table, then ServiceNow turns it into an incident [14] | Sends an event, which can become an alert and then an incident [15] |
| **Set-up in ServiceNow** | One integration user and one sign-in | Also a holding table and a field map | Also the Event Management product and rules |
| **Stops duplicates** | Touchdown looks up the run first | The field map matches on the run | Events with the same key join one alert |
| **Good for** | **Most teams. Build this** | Teams that do not allow direct writes | Teams that already run Event Management |

Offer Import Set later as a setting on the same connector. Leave Event Management until someone asks for it.

### ServiceNow sign-in

| Choice | Use it? |
|---|---|
| **OAuth client credentials** | **Yes.** Made for systems with no person present [16]. ServiceNow links it to an integration user [17] |
| **API key** | Fallback. Tied to a user and limited by an access policy [18] |
| **User name and password** | No |

On some versions the client credentials option is off until an administrator sets `glide.oauth.inbound.client.credential.grant_type.enabled` to true [17]. On newer versions the set-up may be in the Machine Identity Console [19].

### ServiceNow permissions

Create one integration user, marked "Web service access only", with no administrator role.

| Table | Needs | Why |
|---|---|---|
| `incident` | Create, read, write | Open the ticket, find it again, add a note |
| `sys_user` | Nothing | The person's name goes in the text |
| `sys_user_group` | Nothing | The group's ID is typed into the settings |

- **Ready-made role:** `sn_incident_write`, which includes `sn_incident_read` [20]. It is smaller than `itil`, which also covers problems, changes and configuration items [20].
- **Tighter:** a custom role that can only create incidents, and read and update the ones Touchdown opened. This needs a ServiceNow administrator to write the access rules.
- **Import Set instead:** `import_set_loader` [20] plus access to the one holding table. Confirm the exact rights on the real system.
- **Event Management instead:** `evt_mgmt_integration`, which can create events [21].

### ServiceNow example requests

**Sign in**

```http
POST https://example.service-now.com/oauth_token.do
Content-Type: application/x-www-form-urlencoded

grant_type=client_credentials&client_id=<id>&client_secret=<from Key Vault>
```

**1. Look for a ticket for this run**

```http
GET https://example.service-now.com/api/now/table/incident?sysparm_query=correlation_id%3Dtouchdown%3A7b1f0c52-3a51-4a0e-9c0b-2f7d1c9f4e11&sysparm_fields=sys_id,number,state,correlation_id&sysparm_limit=2
Authorization: Bearer <token>
Accept: application/json
```

ServiceNow ignores the parts of a search it does not understand [13], so a mistake could return somebody else's ticket. **Always check that the returned `correlation_id` is exactly ours before using it.**

**2. None found: open one**

```http
POST https://example.service-now.com/api/now/table/incident?sysparm_fields=sys_id,number,correlation_id
Authorization: Bearer <token>
Content-Type: application/json
Accept: application/json

{
  "short_description": "Touchdown failed: LAPTOP-042 - Company Portal did not install",
  "description": "User: Sam Lee (sam.lee@contoso.com)\nDevice: LAPTOP-042, laptop, Contoso Book 5\nSerial: ABC1234\nWindows: Windows 11 Pro 25H2, build 26200\nLive page: https://live.example.com/?run=7b1f0c52",
  "work_notes": "Error 0x87D1041C: the app was not found after it installed.\nTries: 3\nNext step: check the app's detection rule.\nLast 10 log lines: ...",
  "urgency": "2",
  "impact": "3",
  "assignment_group": "<group ID from settings>",
  "correlation_id": "touchdown:7b1f0c52-3a51-4a0e-9c0b-2f7d1c9f4e11",
  "correlation_display": "Touchdown"
}
```

Success is `201` with the new `sys_id` and `number`.

**3. The computer recovers: add a note**

```http
PATCH https://example.service-now.com/api/now/table/incident/<sys_id>
Authorization: Bearer <token>
Content-Type: application/json

{ "work_notes": "Touchdown finished at 10:42 AM. Total time 1 h 12 min. Nothing is still waiting. [run 7b1f0c52, event 41]" }
```

Touchdown never closes or reopens a ticket. A person decides that.

### The other tools

| | Jira Service Management | Freshservice | Zendesk |
|---|---|---|---|
| **Open** | `POST /rest/servicedeskapi/request` [22] | `POST /api/v2/tickets` [23] | `POST /api/v2/tickets` [24] |
| **Add an internal note** | `POST .../request/{key}/comment` with `public: false` [22] | `POST /api/v2/tickets/{id}/notes` with `private: true` [23] | `PUT /api/v2/tickets/{id}` with a comment and `public: false` [25] |
| **Sign-in** | Service account with OAuth. Tokens last 60 minutes [26] | API key, or OAuth [23] | OAuth client credentials. **API keys stop on 30 April 2027** and new ones are already blocked [27] |
| **Permission** | `write:servicedesk-request`, and permission to create requests in that service desk [22] | `freshservice.tickets.create`, `.view` and `.edit`. Scope for notes not confirmed | `tickets:read` and `tickets:write`, with an agent user [24] |
| **Find the ticket by run** | A "Touchdown run" field on the request form | A tag, such as `td-7b1f0c52...`. Text custom fields are not listed as searchable [23] | `external_id`. It is searchable but not forced to be unique [24] |
| **Watch out for** | Search can lag by seconds to minutes [28] | Limits are 100 to 500 calls a minute by plan [23] | `Idempotency-Key` stops repeats for two hours. A retry must send exactly the same body [29] |

### The signed webhook

This follows the open Standard Webhooks rules [30], so receivers can use existing libraries.

```http
POST https://automation.example.com/touchdown
Content-Type: application/json
webhook-id: td_7b1f0c52-3a51-4a0e-9c0b-2f7d1c9f4e11_failed_37
webhook-timestamp: 1798282920
webhook-signature: v1,<base64 signature>

{
  "type": "touchdown.failed",
  "schema": 1,
  "action": "open",
  "ticketKey": "touchdown:7b1f0c52-3a51-4a0e-9c0b-2f7d1c9f4e11",
  "eventSeq": 37,
  "time": "2026-12-26T11:02:00Z",
  "user": { "name": "Sam Lee", "email": "sam.lee@contoso.com" },
  "device": { "name": "LAPTOP-042", "type": "laptop", "make": "Contoso", "model": "Book 5", "serial": "ABC1234" },
  "windows": { "version": "Windows 11 Pro 25H2", "build": "26200" },
  "problem": { "item": "Company Portal", "code": "0x87D1041C", "meaning": "The app was not found after it installed.", "tries": 3, "nextStep": "Check the app's detection rule." },
  "link": "https://live.example.com/?run=7b1f0c52"
}
```

- **Signature:** HMAC-SHA256 over `id.timestamp.body`, using the exact bytes sent. The secret is 24 to 64 random bytes, stored with a `whsec_` prefix.
- **Receiver:** check the signature, refuse old timestamps (five minutes is sensible), and ignore a `webhook-id` it has already seen.
- **Retries:** keep the same `webhook-id` and body. Make a new timestamp and signature.
- **Changing the secret:** send two signatures, separated by a space, until the receiver has switched.
- **Safety:** HTTPS only, do not follow redirects, and refuse private or internal addresses. Only an administrator can set the address.

## 3. One connector shape

Everything difficult lives in shared code. Each adapter only translates.

| Adapter function | Gets | Returns |
|---|---|---|
| `Find` | Ticket key | Ticket ID, or nothing |
| `Create` | Ticket key and message | Ticket ID, number and link |
| `AddNote` | Ticket ID and message | Done |

Each call ends in one of four ways: **done**, **try later** (with a wait time if given), **refused** (needs a person), or **unknown** (no answer came back). The webhook has no `Find`. It sends `open` or `note`, and the receiver matches on `ticketKey`.

### Settings and secrets

One Key Vault secret, `touchdown-connectors`, holds the list, like `touchdown-webhooks` today. Each password or key is a separate secret, so it can be changed on its own. The relay can already read secrets in this vault, so it needs no new Azure role.

```json
[ {
  "name": "service-desk",
  "kind": "servicenow",
  "url": "https://example.service-now.com",
  "secretName": "touchdown-connector-service-desk",
  "events": [ "failed", "overdue" ],
  "settings": { "clientId": "...", "assignmentGroup": "...", "urgency": "2", "impact": "3" }
} ]
```

### What each event does

| Event | No ticket for this run | Ticket already exists |
|---|---|---|
| Failed or overdue | Open one | Add a note |
| Completed | Do nothing | Add a "recovered" note |
| Started, accepted, declined | Do nothing | Do nothing |

If the computer recovers before the ticket could be opened, no ticket is opened and the history says why. If it fails again after recovering, the same ticket gets a note.

### Never two tickets for one run

1. **One row per run and connector.** Add a `Tickets` table. The run and connector name are the row's key, and Azure requires that key to be unique [31]. The relay adds the row before it queues the message, so a "completed" that arrives early still knows a ticket is on its way.
2. **One worker at a time.** A worker claims the row for a few minutes using the row's version tag. Anyone else tries later.
3. **Look before creating.** Call `Find` before every `Create`, including retries.
4. **Save the ticket ID straight away.**
5. **Remember finished events.** Keep the event numbers already handled, so a repeated delivery adds no second note. The queued message must therefore carry the event number, which it does not today.

**What this does not cover.** If the ticket tool creates a ticket but its answer is lost, step 3 has to find it:

| Tool | After a lost answer |
|---|---|
| ServiceNow | Look up `correlation_id`. For a firm guarantee, ask the ServiceNow administrator for a rule that refuses a second incident with the same value |
| Zendesk | Same `Idempotency-Key` within two hours, then `external_id` |
| Jira, Freshservice | Wait at least 10 minutes before looking. A small risk remains because search can lag |
| Webhook | The receiver must ignore a repeated `webhook-id` |

A repeated **note** is possible in the same rare case. Each note shows its event number, so it is easy to spot.

### Trying again

Today a message is tried 8 times, about 2 minutes apart, then moved to a "poison" queue. An outage of more than about 15 minutes would lose the ticket until someone looks there. Tickets need longer.

| Answer | What to do |
|---|---|
| 200 to 299 | Done |
| 401 | Get a new token and try once more, then treat as refused |
| 408, 429, 500 to 599, or no answer | Try later. Use the tool's `Retry-After` time if it gives one |
| 300 to 399 | Refused. Never follow it |
| Other 400s | Refused. Trying again will not help |

For "try later", put a new copy on the queue with a longer wait: 1, 5, 15 and 60 minutes, then every 4 hours for up to 2 days, with a little random variation. Azure allows a wait of up to 7 days [1]. For "refused" or out of time, mark the row as stuck, write it to the history, and tell the IT channel. Never log secrets or a full error reply.

## 4. Field mapping

| Shared field | ServiceNow | Jira Service Management | Freshservice | Zendesk | Webhook | Email |
|---|---|---|---|---|---|---|
| Ticket key (run) | `correlation_id` | "Touchdown run" field | `tags` | `external_id` | `ticketKey` | Not shown |
| Title | `short_description` | `summary` | `subject` | `subject` | `type` and `problem.item` | Subject |
| User name and email | `description` | `description` | `description` | First comment | `user` | Body |
| Device name, type, make, model | `description` | `description` | `description` | First comment | `device` | Body |
| Serial number | `description` | `description` | `description` | First comment | `device.serial` | Body, not HR |
| Windows version and build | `description` | `description` | `description` | First comment | `windows` | Body, not HR |
| Time | `description` | `description` | `description` | First comment | `time` | Body |
| Link to live page | `description` | `description` | `description` | First comment | `link` | Button, not HR |
| **Failed:** app, error code, meaning, tries, next step | `work_notes` | Internal comment | Private note | Internal comment | `problem` | Body, not HR |
| **Failed:** last 10 log lines | `work_notes` | Internal comment | Private note | Internal comment | `logTail`, off by default | Not sent |
| **Overdue:** time so far, done, still waiting, last event | `work_notes` | Internal comment | Private note | Internal comment | `progress` | Body |
| **Overdue:** disk, memory, network | `work_notes` | Internal comment | Private note | Internal comment | `health` | Body, not HR |
| **Completed:** finish time, total time | `work_notes` | Internal comment | Private note | Internal comment | `action: note` | Body |
| Urgency | `urgency`, `impact` | Set by the request type | `priority`, `urgency`, `impact` | `priority` | Not sent | Not used |
| Team | `assignment_group` | `serviceDeskId`, `requestTypeId` | `group_id` | `group_id` | Not sent | Recipient list |

- Freshservice also requires `status` (2 is open), `priority`, and a requester [23]. Use a fixed service address as the requester, so a device cannot open a ticket in someone else's name.
- Zendesk must not email the user by accident. Send every comment as internal.
- Policy decisions and decline reasons never go into tickets.
- Email, device type, model and Windows version need the new `about` data. For older clients, show "Not known".

## 5. Build order

1. Make the queued message small, and add the event number.
2. Email through Graph.
3. The shared connector code, the `Tickets` table and the longer retry. Test offline with pretend answers.
4. **ServiceNow, first connector.** The owner asked for it by name, and it uses every part of the shape: sign-in, look up, create and add a note.
5. The signed webhook.
6. Zendesk, Jira Service Management and Freshservice, in the order people ask for them.

**Tests to pass before release:** the same event twice, two workers at once, a lost answer after a create, "completed" arriving first, overdue then failed, a two-hour outage, a wrong password, a search that returns the wrong ticket, and an HR message with no technical details.

**If Touchdown is later hosted for other companies:** this plan assumes the relay runs in the owner's own tenant, and a managed identity belongs to that one tenant. A shared service needs a different sign-in for email, with each company making its own Exchange rule. Settings, secrets and ticket rows must also be kept apart per company.

## 6. What the owner would approve

| What | Who approves | Exact permission |
|---|---|---|
| Email | Exchange administrator (Organization Management) | `Application Mail.Send` for the relay, limited to the Touchdown mailbox. **No Entra `Mail.Send`** |
| ServiceNow | ServiceNow administrator | Integration user with `sn_incident_write`, plus an OAuth client credentials sign-in |
| Azure | Nobody new | No new role. One new queue or queue message type, one new table |

The owner also needs to choose the mailbox name, the recipients, and a ServiceNow test system.

## 7. Not confirmed

- **Exchange limit with a managed identity.** Microsoft's page speaks of service principals, which a managed identity has, but does not name managed identities. Test it first.
- **ServiceNow sign-in steps.** The official step-by-step pages would not open. The property name, token address and user link come from search extracts of ServiceNow support and community pages.
- **ServiceNow roles.** These come from search extracts, some for old versions or from the community. Check them on the real system.
- **`correlation_id`.** Its use and 100-character limit come from community pages. Our key is 46 characters. ServiceNow does not appear to force it to be unique.
- **Event Management licence.** I could not confirm whether it is sold separately.
- **Jira service accounts.** Atlassian's page names Jira but not Jira Service Management.
- **Freshservice notes.** The official notes section could not be read, so `private: true` comes from other examples. Search delay is also unknown.
- **Azure Communication Services.** Microsoft's pages disagree about new resources, as noted above.
- **Prices** are from documentation, not a quote.

## Sources

1. Queue message size and wait: https://learn.microsoft.com/en-us/rest/api/storageservices/put-message
2. Exchange role-based access for applications: https://learn.microsoft.com/en-us/exchange/permissions-exo/application-rbac
3. Exchange Online limits: https://learn.microsoft.com/en-us/office365/servicedescriptions/exchange-online-service-description/exchange-online-limits
4. Azure email pricing: https://learn.microsoft.com/en-us/azure/communication-services/concepts/email-pricing
5. Graph limits, Outlook section: https://learn.microsoft.com/en-us/graph/throttling-limits
6. Azure Communication Services limits: https://learn.microsoft.com/en-us/azure/communication-services/concepts/service-limits
7. Azure Communication Services retirement guide: https://learn.microsoft.com/en-us/azure/communication-services/acs-retirement-and-breaking-changes-guide
8. SMTP password sign-in timeline, updated December 2026: https://techcommunity.microsoft.com/blog/exchange/updated-exchange-online-smtp-auth-basic-authentication-deprecation-timeline/4489835
9. High Volume Email: https://learn.microsoft.com/en-us/exchange/mail-flow-best-practices/high-volume-mails-m365
10. Graph sendMail: https://learn.microsoft.com/en-us/graph/api/user-sendmail?view=graph-rest-1.0
11. What happens after sendMail: https://learn.microsoft.com/en-us/graph/outlook-things-to-know-about-send-mail
12. DKIM for custom domains: https://learn.microsoft.com/en-us/defender-office-365/email-authentication-dkim-configure
13. ServiceNow Table API: https://www.servicenow.com/docs/r/api-reference/rest-apis/c_TableAPI.html
14. ServiceNow Import Set API: https://www.servicenow.com/docs/r/api-reference/rest-apis/c_ImportSetAPI.html
15. ServiceNow event web service (search extract only): https://docs.servicenow.com/bundle/rome-it-operations-management/page/product/event-management/task/send-events-via-web-service.html
16. ServiceNow client credentials: https://www.servicenow.com/docs/r/platform-security/authentication/client-credential-grant.html
17. ServiceNow client credentials set-up (search extract only): https://support.servicenow.com/kb?id=kb_article_view&sysparm_article=KB1645212
18. ServiceNow API keys (community, search extract only): https://www.servicenow.com/community/developer-advocate-blog/inbound-rest-api-keys/ba-p/2854924
19. ServiceNow Machine Identity Console (search extract only): https://support.servicenow.com/kb?id=kb_article_view&sysparm_article=KB2025511
20. ServiceNow roles (search extracts only): https://docs.servicenow.com/bundle/orlando-platform-administration/page/administer/roles/reference/r_BaseSystemRoles.html and, for the incident roles, https://www.servicenow.com/community/upgrades-and-patching-forum/licensing-information-about-sn-incident-read-and-sn-incident/td-p/3196407
21. ServiceNow event role (search extract only): https://docs.servicenow.com/bundle/orlando-it-operations-management/page/product/event-management/reference/r_InstalledWithEventManagement.html
22. Jira Service Management requests (comment details from a search extract): https://developer.atlassian.com/cloud/jira/service-desk/rest/api-group-request/
23. Freshservice API: https://api.freshservice.com/v2/
24. Zendesk tickets: https://developer.zendesk.com/api-reference/ticketing/tickets/tickets/
25. Zendesk comments: https://developer.zendesk.com/api-reference/ticketing/tickets/ticket_comments/
26. Atlassian service account sign-in: https://support.atlassian.com/user-management/docs/create-oauth-2-0-credential-for-service-accounts/
27. Zendesk move away from API keys: https://developer.zendesk.com/documentation/authentication/oauth-migration/
28. Jira search delay: https://developer.atlassian.com/cloud/jira/platform/search-and-reconcile/
29. Zendesk repeat protection: https://developer.zendesk.com/api-reference/ticketing/introduction/
30. Standard Webhooks: https://github.com/standard-webhooks/standard-webhooks/blob/main/spec/standard-webhooks.md
31. Azure table keys: https://learn.microsoft.com/en-us/rest/api/storageservices/insert-entity
