# Teams and Slack messages

**Recommendation.** For Teams, keep the Workflows webhook we already use: it needs no app, no admin approval beyond the Workflows app, and each customer can set it up in their own tenant. For Slack, move from the incoming webhook to a small Slack app that each customer creates from a ready-made file, because it is about the same work to set up and gives one thread per computer, a status card that updates itself, and direct messages. Do not build a Teams bot or use Microsoft Graph now; look at a Teams bot again only if we run one central platform for many tenants.

Checked against official documentation on 26 December 2026. Slack's documentation has moved from api.slack.com to docs.slack.dev, so the links go there. Items marked **Not confirmed** are listed again at the end.

## Teams: the three ways

| | Workflows webhook (**chosen**) | Bot in a Teams app | Microsoft Graph |
|---|---|---|---|
| Set-up for a small IT team | Low. Pick a template, pick the channel, copy the address [T1][T2]. No premium license [T2] | High. Azure Bot, app package, approval in Teams, install in the team, and code that remembers where to post [T5] | Ruled out, see below |
| Card size | 28 KB [T1] | Not looked up; keep to 28 KB | Not looked up |
| Limits | 4 requests a second [T1]. The Workflows bot is limited to 25 posts in 5 minutes per connection [T3] | 7 a second, 60 in 30 seconds and 1,800 an hour per conversation; 50 a second per app per tenant [T4] | Not looked up |
| Update a card in place | Not with the ready-made template. A hand-built workflow can, using "Update an adaptive card" and the saved message ID [T3] | Yes [T5] | Only when signed in as a person [T7] |
| One thread per computer | Not with the ready-made template. A hand-built workflow can reply in a channel [T3] | Yes [T5] | Only when signed in as a person |
| Direct messages | To one fixed chat chosen at set-up [T2] | Yes, once the app is installed for that person [T5] | Only when signed in as a person |
| Secrets | The address itself. Anyone holding it can post if the workflow is set to "Anyone" [T8] | None with a managed identity [T6] | A stored sign-in for a real person |
| Many separate tenants | Yes. Each tenant makes its own | Hard. See below | Poor |

**The old connectors are gone.** Office 365 connectors, including the old Teams incoming webhooks, were retired in May 2026 [T1], with the switch-off completed on 22 May 2026 [T9]. Any old address must be replaced with a Workflows one. Our card format is the one Workflows expects, so only the address changes.

**Why not Graph.** With app-only sign-in, Graph allows posting to a channel only for moving old messages into Teams [T10]. Normal posting needs a signed-in person, which a background service should not depend on. Microsoft also says it breaks the terms of use to treat Teams as a log file: only send messages people will read [T10].

**Why not a bot yet.** Microsoft stopped the creation of new multi-tenant bots after 31 July 2025 and points to single-tenant or managed identity bots [T6]. One bot serving every customer would therefore probably need a Teams Store listing (**Not confirmed**; only community answers say so). One bot per customer means every customer does the high-effort set-up.

### What the owner must know about Workflows

- **It belongs to a person.** If that person leaves, the workflow can be left without an owner. Add a second owner on day one [T1].
- **It can switch itself off.** This happens after 14 days of constant errors, and may happen after 90 days without use unless the owner has a premium license. Owners are warned 30 days before the 90-day switch-off [T11]. A quiet "failed only" channel could hit this, so send a test message every month or so.
- **Busy days can hit the limit.** Twenty-five posts in 5 minutes is easy to pass when a room of computers is set up together. Leave "started" off for the main channel.
- **Private channels: Microsoft's pages disagree.** One says they work [T1], the other says they do not [T3]. Use a standard channel until we have tested it.
- **US government clouds:** the Workflows bot is not supported there [T3].

### Closing the "anyone with the address" gap

A workflow can be limited to named callers, and Microsoft documents allowing an app identity by its object ID [T8]. The relay already has a managed identity, so it could prove who it is and a leaked address would be useless. That page describes the general web request trigger; the Teams trigger has the same three choices [T3], but we have not tested it with a managed identity (**Not confirmed**). Try it in the test tenant before offering it. When the choice is "Anyone", the relay must not send a sign-in token, because the post then fails [T3].

## Slack: the three ways

"Web API" and "app" are the same choice in Slack: an app's bot token is what lets the relay call the Web API.

| | Incoming webhook (today) | Own Slack app with a bot token (**chosen**) | One shared app for all customers |
|---|---|---|---|
| Set-up for a small IT team | Low. Create an app, turn on webhooks, pick a channel [S1] | Low. Create the app from our file, install it, copy the token, invite it to the channel [S2] | Lowest for them, highest for us: we must run the install and sign-in pages [S3] |
| Message size | 50 blocks [S4]; 3,000 characters in a section and 10 fields [S5] | The same | The same |
| Limits | 1 a second, short bursts allowed [S6] | About 1 a second per channel [S7] | The same, per workspace |
| Update a message in place | No documented way, and the answer has no message ID [S1] | Yes, its own messages, 50+ a minute [S8] | Yes |
| One thread per computer | Not practical. The message ID must be looked up another way [S1] | Yes. Slack returns the ID and we reply to it [S7] | Yes |
| Direct messages | No. One address, one fixed channel [S1] | Yes, by user ID [S7]. Finding someone by email needs the extra permission `users:read.email` [S9] | Yes |
| Secrets | One address per channel | One token per workspace. It does not expire unless token rotation is turned on, and rotation cannot be turned off again [S10] | One token per customer, kept by us |
| Many separate tenants | Yes. Each makes its own | Yes. Each makes its own | Yes. Slack says apps meant for commercial use should be listed in its Marketplace [S3] |

**Trade-off to accept:** the bot token can post to every channel the app is invited to, while a webhook address reaches only one. Keep it in Key Vault, ask only for `chat:write`, and leave token rotation off for now.

Existing Slack webhook addresses keep working. They simply get separate messages instead of a thread.

### The ready-made file for the Slack app

```json
{
  "display_information": {
    "name": "Touchdown",
    "description": "Tells IT when new computers are ready or need help"
  },
  "features": {
    "bot_user": { "display_name": "Touchdown", "always_online": false }
  },
  "oauth_config": {
    "scopes": { "bot": ["chat:write"] }
  },
  "settings": {
    "org_deploy_enabled": false,
    "socket_mode_enabled": false,
    "token_rotation_enabled": false
  }
}
```

### How one thread per computer works

1. The first message for a setup is posted to the channel. The relay saves the channel ID and message ID that Slack returns, stored by setup number and channel name.
2. Each later message updates that first card, so the channel always shows the current state.
3. Each later message is also posted as a reply in the thread, which keeps the history. "Failed" and "overdue" replies are also shown in the channel (`reply_broadcast`).
4. If the first message is missing, for example because the channel does not get "started", the later one becomes the first card.
5. If a card was posted but saving its ID failed, the relay logs it and does not post again.
6. Two messages for one setup can be handled at the same moment. Only a newer event may replace the card, judged by event number.

A decision ("accepted" or "declined") goes to its own channel or direct message, never into the IT thread, unless the owner chooses that.

## The cards

### What is built now

This is what the relay sends today, on the Workflows webhook (Adaptive Card 1.2). The rules, table and examples below it are the plan from before. Where they differ, this part is right. The full list of groups is in [ARCHITECTURE.md](../ARCHITECTURE.md), section 6.2.

| Message | Title | The one sentence (examples) | Groups |
|---|---|---|---|
| Started | Setup started: LDRY-1 | Nothing to do. 4 to install now, 2 steps after sign-in. | Applications, After sign-in, Security, Timing, Computer |
| Completed | Ready to work: LDRY-1 | Nothing to do. Ready in 41 min, all 6 steps done. | Needs attention (only when something is wrong), Applications, After sign-in, Scripts, Security, Policy, Timing, Computer |
| Overdue | Taking too long: LDRY-1 | Waiting for OneDrive, 5 of 6 steps done. Ask the person to finish it. | Needs attention, Applications, After sign-in, Scripts, Security, Timing, Computer |
| Failed | Setup did not finish: LDRY-1 | Google Chrome did not install. Restart the computer. If it fails again, look at the app's own install log. | The same as overdue, then the last log lines |
| Accepted | Policy accepted: LDRY-1 | Nothing to do. The answer is saved. | Policy, Computer |
| Declined | Policy declined: LDRY-1 | Talk to them about it. They are asked again at the next sign-in. | Policy, Computer |

A finished computer looks like this:

```text
Ready to work: LDRY-1
Alex Example, alex@example.com
Nothing to do. Ready in 41 min, all 6 steps done.

Applications
  Microsoft 365 apps    (done) 16.0.19530.20138
  Google Chrome         (done) 143.0.7499.110
After sign-in
  Company Portal        (done) done
  OneDrive              (done) signed in, Desktop, Documents and Pictures backed up, syncing
Security
  Security protection   (done) in place
  BitLocker             (done) on
Policy
  Computer use policy   (done) accepted by Alex Example
  When                  Dec 28, 9:44 AM
  Record                TD-EXAMPLE-0001
Timing
  Started               Dec 28, 9:00 AM
  Device setup          31 min
  At the desktop        10 min
  Finished              Dec 28, 9:41 AM
Computer
  Model                 Contoso Book 5 (laptop)
  Serial                EX4MPL3
```

"(done)" is a green tick in the real message. What OneDrive says depends on what the computer reports.

### Rules for all six

- **In the card:** the title, one plain sentence, and at most eight facts. **Behind the link:** everything else.
- Slack allows ten fields in one section [S5], so eight leaves room.
- The owner's wording from `messages` replaces the title and the sentence. The facts and links stay fixed, so a typing mistake cannot remove them.
- Put the values in first, then escape the result. Every value from a device is untrusted. Teams reads Markdown; Slack needs `&`, `<` and `>` escaped in formatted text.
- Before sign-in, User is "Not signed in yet".
- Leave out a fact that is empty. Never show "unknown" or a blank line.
- Titles are cut at 150 characters, which is Slack's header limit [S11].
- Colour is never the only signal. The title says what happened.
- Slack links are written as text links, not buttons. A Slack link button still sends a reply that the app must answer [S12], and we have nothing listening.
- In Teams, use the "open link" button. Adaptive Card version 1.4 is fine; Teams supports up to 1.6 [T12].

### What goes where

Every card has User (name and email), Device (name and type), Serial and Time. This table shows what is added.

| Message | Title | Also in the card | Behind the link |
|---|---|---|---|
| Started | Setup started: {device} | Model, Waiting for (number of apps), Group tag | Windows version and build, Touchdown version, names of the apps |
| Completed | Ready to use: {device} | Total time, Device setup and desktop time, Apps (number, and any retries) | Start and finish, every app with version and retries, model, Windows |
| Overdue | Taking too long: {device} | Time so far, Done (x of y), Still waiting (up to three names and how long), Last thing that happened | Disk, memory, network, all steps, model, Windows |
| Failed | Setup needs help: {device} | What failed, Error (code and plain meaning), Tries, What to do next | Last 10 log lines, all steps, model, Windows |
| Accepted | Policy accepted: {user} | Policy, Record number | Exact wording by the box, opened and accepted times, fingerprint, model, Windows |
| Declined | Policy declined: {user} | Policy, Reason, Times declined, Asked again, Record number | Exact wording, opened and declined times, fingerprint, model, Windows |

"Failed" and "overdue" link to the live page. "Accepted" and "declined" link to the record, and the IT version also links to the live page.

**HR version of accepted and declined.** Shows only the person, policy, decision, time, record number and the record link. The reason is left out as well: only a place that gets the technical details sees it. No serial, model, Windows, fingerprint or live page link. The examples below show the IT version; the HR version removes the Device and Serial facts and the second link.

**The reason is personal.** Someone may write something private there. Send "declined" only to channels that ask for it, never to everyone who hears "completed".

## Example payloads

All names, addresses and numbers are made up. The Slack examples use the app; for an old Slack webhook, remove `channel`, `unfurl_links` and `unfurl_media`.

### Completed, Teams

```json
{
  "type": "message",
  "attachments": [
    {
      "contentType": "application/vnd.microsoft.card.adaptive",
      "contentUrl": null,
      "content": {
        "$schema": "http://adaptivecards.io/schemas/adaptive-card.json",
        "type": "AdaptiveCard",
        "version": "1.4",
        "body": [
          { "type": "TextBlock", "text": "Ready to use: LAPTOP-0142", "weight": "Bolder", "size": "Medium", "color": "Good", "wrap": true },
          { "type": "TextBlock", "text": "Everything is installed and the computer is ready for Alex Example.", "wrap": true },
          {
            "type": "FactSet",
            "facts": [
              { "title": "User", "value": "Alex Example (alex@example.com)" },
              { "title": "Device", "value": "LAPTOP-0142 (laptop)" },
              { "title": "Serial", "value": "EX4MPL3" },
              { "title": "Time", "value": "Dec 26, 2026 10:42 AM" },
              { "title": "Total time", "value": "47 min" },
              { "title": "Split", "value": "Device setup 31 min, desktop 16 min" },
              { "title": "Apps", "value": "9 of 9 installed, 1 needed a second try" }
            ]
          }
        ],
        "actions": [
          { "type": "Action.OpenUrl", "title": "See all details", "url": "https://touchdown.example.com/#run=11111111-2222-3333-4444-555555555555" }
        ]
      }
    }
  ]
}
```

### Completed, Slack

```json
{
  "channel": "C0123456789",
  "text": "Ready to use: LAPTOP-0142",
  "unfurl_links": false,
  "unfurl_media": false,
  "blocks": [
    { "type": "header", "text": { "type": "plain_text", "text": "Ready to use: LAPTOP-0142", "emoji": true } },
    { "type": "section", "text": { "type": "plain_text", "text": "Everything is installed and the computer is ready for Alex Example." } },
    {
      "type": "section",
      "fields": [
        { "type": "plain_text", "text": "User\nAlex Example (alex@example.com)" },
        { "type": "plain_text", "text": "Device\nLAPTOP-0142 (laptop)" },
        { "type": "plain_text", "text": "Serial\nEX4MPL3" },
        { "type": "plain_text", "text": "Time\nDec 26, 2026 10:42 AM" },
        { "type": "plain_text", "text": "Total time\n47 min" },
        { "type": "plain_text", "text": "Split\nDevice setup 31 min, desktop 16 min" },
        { "type": "plain_text", "text": "Apps\n9 of 9 installed, 1 needed a second try" }
      ]
    },
    { "type": "section", "text": { "type": "mrkdwn", "text": "<https://touchdown.example.com/#run=11111111-2222-3333-4444-555555555555|See all details>" } }
  ]
}
```

### Failed, Teams

```json
{
  "type": "message",
  "attachments": [
    {
      "contentType": "application/vnd.microsoft.card.adaptive",
      "contentUrl": null,
      "content": {
        "$schema": "http://adaptivecards.io/schemas/adaptive-card.json",
        "type": "AdaptiveCard",
        "version": "1.4",
        "body": [
          { "type": "TextBlock", "text": "Setup needs help: LAPTOP-0142", "weight": "Bolder", "size": "Medium", "color": "Attention", "wrap": true },
          { "type": "TextBlock", "text": "Company Portal did not install after 3 tries.", "wrap": true },
          {
            "type": "FactSet",
            "facts": [
              { "title": "User", "value": "Alex Example (alex@example.com)" },
              { "title": "Device", "value": "LAPTOP-0142 (laptop)" },
              { "title": "Serial", "value": "EX4MPL3" },
              { "title": "Time", "value": "Dec 26, 2026 10:42 AM" },
              { "title": "What failed", "value": "Company Portal" },
              { "title": "Error", "value": "0x80070643: the installer reported a problem" },
              { "title": "Tries", "value": "3" },
              { "title": "What to do next", "value": "Restart the computer. If it fails again, check the app in Intune." }
            ]
          }
        ],
        "actions": [
          { "type": "Action.OpenUrl", "title": "See the log and all steps", "url": "https://touchdown.example.com/#run=11111111-2222-3333-4444-555555555555" }
        ]
      }
    }
  ]
}
```

### Failed, Slack

This is the reply in the computer's thread, also shown in the channel. `thread_ts` is the saved ID of the first card.

```json
{
  "channel": "C0123456789",
  "thread_ts": "1798300000.000100",
  "reply_broadcast": true,
  "text": "Setup needs help: LAPTOP-0142",
  "unfurl_links": false,
  "unfurl_media": false,
  "blocks": [
    { "type": "header", "text": { "type": "plain_text", "text": "Setup needs help: LAPTOP-0142", "emoji": true } },
    { "type": "section", "text": { "type": "plain_text", "text": "Company Portal did not install after 3 tries." } },
    {
      "type": "section",
      "fields": [
        { "type": "plain_text", "text": "User\nAlex Example (alex@example.com)" },
        { "type": "plain_text", "text": "Device\nLAPTOP-0142 (laptop)" },
        { "type": "plain_text", "text": "Serial\nEX4MPL3" },
        { "type": "plain_text", "text": "Time\nDec 26, 2026 10:42 AM" },
        { "type": "plain_text", "text": "What failed\nCompany Portal" },
        { "type": "plain_text", "text": "Error\n0x80070643: the installer reported a problem" },
        { "type": "plain_text", "text": "Tries\n3" },
        { "type": "plain_text", "text": "What to do next\nRestart the computer. If it fails again, check the app in Intune." }
      ]
    },
    { "type": "section", "text": { "type": "mrkdwn", "text": "<https://touchdown.example.com/#run=11111111-2222-3333-4444-555555555555|See the log and all steps>" } }
  ]
}
```

### Declined, Teams

```json
{
  "type": "message",
  "attachments": [
    {
      "contentType": "application/vnd.microsoft.card.adaptive",
      "contentUrl": null,
      "content": {
        "$schema": "http://adaptivecards.io/schemas/adaptive-card.json",
        "type": "AdaptiveCard",
        "version": "1.4",
        "body": [
          { "type": "TextBlock", "text": "Policy declined: Alex Example", "weight": "Bolder", "size": "Medium", "color": "Warning", "wrap": true },
          { "type": "TextBlock", "text": "Alex Example declined the Acceptable Use Policy. They can still use the computer.", "wrap": true },
          {
            "type": "FactSet",
            "facts": [
              { "title": "User", "value": "Alex Example (alex@example.com)" },
              { "title": "Device", "value": "LAPTOP-0142 (laptop)" },
              { "title": "Serial", "value": "EX4MPL3" },
              { "title": "Time", "value": "Dec 26, 2026 10:42 AM" },
              { "title": "Reason", "value": "I want to ask HR about section 4 first." },
              { "title": "Times declined", "value": "2" },
              { "title": "Asked again", "value": "At the next sign-in" },
              { "title": "Record", "value": "TD-EXAMPLE-0001" }
            ]
          }
        ],
        "actions": [
          { "type": "Action.OpenUrl", "title": "Open the record", "url": "https://touchdown.example.com/records/TD-EXAMPLE-0001" },
          { "type": "Action.OpenUrl", "title": "See the computer", "url": "https://touchdown.example.com/#run=11111111-2222-3333-4444-555555555555" }
        ]
      }
    }
  ]
}
```

### Declined, Slack

```json
{
  "channel": "C0987654321",
  "text": "Policy declined: Alex Example",
  "unfurl_links": false,
  "unfurl_media": false,
  "blocks": [
    { "type": "header", "text": { "type": "plain_text", "text": "Policy declined: Alex Example", "emoji": true } },
    { "type": "section", "text": { "type": "plain_text", "text": "Alex Example declined the Acceptable Use Policy. They can still use the computer." } },
    {
      "type": "section",
      "fields": [
        { "type": "plain_text", "text": "User\nAlex Example (alex@example.com)" },
        { "type": "plain_text", "text": "Device\nLAPTOP-0142 (laptop)" },
        { "type": "plain_text", "text": "Serial\nEX4MPL3" },
        { "type": "plain_text", "text": "Time\nDec 26, 2026 10:42 AM" },
        { "type": "plain_text", "text": "Reason\nI want to ask HR about section 4 first." },
        { "type": "plain_text", "text": "Times declined\n2" },
        { "type": "plain_text", "text": "Asked again\nAt the next sign-in" },
        { "type": "plain_text", "text": "Record\nTD-EXAMPLE-0001" }
      ]
    },
    { "type": "section", "text": { "type": "mrkdwn", "text": "<https://touchdown.example.com/records/TD-EXAMPLE-0001|Open the record>  |  <https://touchdown.example.com/#run=11111111-2222-3333-4444-555555555555|See the computer>" } }
  ]
}
```

## What must change in the code

**Fix first, it is a fault today**

1. **Long setups can stop reporting.** `Invoke-TdIngest` puts the whole setup, including its log, into each Teams or Slack queue message. A queue message can hold 64 KB [A1]. Measured offline with 80-character log lines, the message is 59,020 bytes at 200 lines and 73,620 at 250. Past the limit the queue should refuse it, the relay then answers "try again later", and the computer sends the same report again with the same result. Send only the fields the card needs, not the log.

**Needed for the new messages**

2. `Get-TdMessage` needs the new facts, the owner's wording, separate titles for all six types, and an HR version. `declined` must be added to the accepted event types and to the list of events that send a message.
3. `Get-TdMessage` puts every fact into one Slack section. That is safe today (eight at most), but the full field list in the shared rules would pass Slack's limit of ten.
4. **Who hears what.** Today "accepted" goes to everyone who gets "completed", and "overdue" to everyone who gets "failed". Make all six choices of their own in `Set-TouchdownWebhook.ps1`, and add an audience (`it` or `hr`). Entries saved before this keep today's behaviour, except that they never get "declined".
5. **Links.** The cards have no links. The relay has no setting for the live page address, and the live page cannot open one computer from a link. It also shows only the last 7 days, so older links need a clear "no longer shown here" message.
6. The record page must exist and be open to HR, behind sign-in, before its link is useful.

**Needed for the Slack app**

7. Add the kind `slackapp` with a token and channel ID, next to `teams` and `slack`. `ConvertFrom-TdWebhookList` currently drops any other kind.
8. Post with `chat.postMessage` and change cards with `chat.update`. Check `ok` in the answer, not only the HTTP code, and wait for the time in `Retry-After` when Slack says to slow down.
9. Save the Slack channel ID, message ID and last event number for each setup and channel.

## What it costs the owner

These are estimates for a person, not measured times.

| Job | How often | Estimate |
|---|---|---|
| Create a Teams workflow, add a second owner, save the address | Once per channel | 10 minutes |
| Create the Slack app from our file, install it, save the token | Once per workspace | 15 minutes |
| Invite the Slack app to a channel | Once per channel | 1 minute |
| Send a test message to quiet Teams channels | About monthly | 1 minute |

## Order of work

1. Fix the queue message size.
2. Build the six cards and the separate choices for who hears what. Keep both webhook kinds.
3. Add links once the live page can open one computer.
4. Add the Slack app with threads.
5. Test limiting the Teams workflow to the relay's own identity.

## Not confirmed

- Whether Workflows can post to private channels. Microsoft's own pages disagree [T1][T3].
- Whether the relay's managed identity can call the Teams webhook trigger when it is limited to named callers.
- Whether Workflows tells the relay when a card was accepted but could not be posted. If it does not, our "sent" record means only "handed over".
- The rate limits printed for the old connectors (for example 100 an hour) are still on Microsoft's page [T13]. It is not clear that they apply to Workflows.
- Whether one bot can serve many tenants without a Teams Store listing.
- Whether updating a Slack card alerts anyone. The design assumes it does not, which is why replies are posted too.
- How the cards look on a phone. Nothing was sent. The JSON was checked for valid form and against the size limits above, not shown in Teams or Slack.

## Sources

Teams
- [T1] https://learn.microsoft.com/en-us/microsoftteams/platform/webhooks-and-connectors/how-to/add-incoming-webhook
- [T2] https://support.microsoft.com/en-us/office/send-messages-in-teams-using-incoming-webhooks-323660ec-12ca-40b1-a1d3-a3df47e808c4
- [T3] https://learn.microsoft.com/en-us/connectors/teams/
- [T4] https://learn.microsoft.com/en-us/microsoftteams/platform/bots/how-to/rate-limit
- [T5] https://learn.microsoft.com/en-us/microsoftteams/platform/bots/how-to/conversations/send-proactive-messages
- [T6] https://learn.microsoft.com/en-us/azure/bot-service/bot-service-quickstart-registration?view=azure-bot-service-4.0
- [T7] https://learn.microsoft.com/en-us/graph/api/chatmessage-update?view=graph-rest-1.0
- [T8] https://learn.microsoft.com/en-us/power-automate/oauth-authentication
- [T9] https://learn.microsoft.com/en-us/microsoftteams/platform/task-modules-and-cards/cards/cards-reference#connector-card-for-microsoft-365-groups
- [T10] https://learn.microsoft.com/en-us/graph/api/channel-post-messages?view=graph-rest-1.0
- [T11] https://learn.microsoft.com/en-us/power-automate/limits-and-config
- [T12] https://learn.microsoft.com/en-us/microsoftteams/platform/task-modules-and-cards/cards/cards-reference
- [T13] https://learn.microsoft.com/en-us/microsoftteams/platform/webhooks-and-connectors/how-to/connectors-using

Slack
- [S1] https://docs.slack.dev/messaging/sending-messages-using-incoming-webhooks
- [S2] https://docs.slack.dev/app-manifests/configuring-apps-with-app-manifests
- [S3] https://docs.slack.dev/app-management/distribution
- [S4] https://docs.slack.dev/reference/block-kit/blocks
- [S5] https://docs.slack.dev/reference/block-kit/blocks/section-block
- [S6] https://docs.slack.dev/apis/web-api/rate-limits
- [S7] https://docs.slack.dev/reference/methods/chat.postMessage
- [S8] https://docs.slack.dev/reference/methods/chat.update
- [S9] https://docs.slack.dev/reference/methods/users.lookupByEmail
- [S10] https://docs.slack.dev/authentication/using-token-rotation/
- [S11] https://docs.slack.dev/reference/block-kit/blocks/header-block
- [S12] https://docs.slack.dev/reference/block-kit/block-elements/button-element

Azure
- [A1] https://learn.microsoft.com/en-us/azure/storage/queues/scalability-targets
