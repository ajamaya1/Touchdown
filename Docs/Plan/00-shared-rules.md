# Shared rules for the next version

This folder is a copy of Touchdown for building the next version. The copy being tested lives next door in `Touchdown`. Never change that one.

## What the owner decided
- The checklist (`touchdown.json`) is edited online in Azure and fetched each time. No rebuild for checklist changes. It is served through the relay, not an open blob link. The built-in copy is the fallback. The relay address stays built in.
- The policy can be typed wording (shown in Touchdown's own window, scroll to the end to unlock) or a link to a page or document (open it to unlock). One of the two per checklist.
- Accept and Decline buttons. Decline asks "Are you sure?" with an optional reason, is recorded like an acceptance, and the policy returns at the next sign-in. With `mustAnswer`, the window stays open until they accept or decline (they can still close it when setup is stuck). With `signOutOnDecline`, declining signs them out after a warning; the answer is saved first.
- No policy versions: nobody is asked again when the policy changes. Each record keeps a SHA-256 fingerprint of what was shown.
- Each decision makes a printable page (HTML) and a data copy (JSON), stored so nobody can change them until a set time is up. Test with an unlocked retention rule: a locked one cannot be undone.
- Other organizations run Touchdown in their own Azure and tenant, through a guided setup. The owner runs only a public website, which holds no customer data. There is no hosted platform.
- Messages: started, completed (finished and success are the same), overdue, failed, accepted, declined. Editable wording lives in the checklist. HR messages leave out technical details.
- Every message has: user name and email ("Not signed in yet" before sign-in), device name, device type (laptop, desktop or virtual machine, plus make and model), serial number, Windows version and build, time, link to the live page.
  - started: start time, Touchdown version, group tag, apps it waits for
  - completed: start, finish and total time, device setup time and desktop time, each app with version, retries
  - overdue: time so far, done, still waiting and for how long, last thing that happened, disk, memory, network
  - failed: app or step, error code with plain meaning, when, tries, last 10 log lines, suggested next step
  - accepted: policy name, exact wording by the box, opened and accepted times, fingerprint, record number, link to the record
  - declined: same as accepted, plus reason, how many times declined, when they are asked again

## Contract between the client and the relay
- `GET /api/config`, same client certificate as `/api/events`. 200 with the checklist JSON and an `ETag`; 304 for a matching `If-None-Match`; 404 when nothing is uploaded. Client: SYSTEM fetches it, checks it fully before use, keeps the last good copy, never blocks the window on it, and ignores any `relayUrl` in it.
- Checklist `accept` keeps today's fields and adds `mode` ("text" or "link"), `title`, `text` (typed wording), `allowDecline`, `mustAnswer`, `signOutOnDecline` (all true/false, false when left out).
- Checklist adds optional `messages`: `{ "<type>": { "title": "...", "body": "..." } }`, with `{user} {email} {device} {deviceType} {model} {serial} {windows} {time} {duration} {apps} {waiting} {error} {policy} {reason}`.
- New event type `declined`. Events `accepted` and `declined` carry `policy`: `{ name, mode, wording, sha256, address, openedUtc, decidedUtc, reason, timesDeclined }`. `sha256` is of the exact UTF-8 text shown, or of the linked file's bytes when it could be read, otherwise empty. `address` is the web address the person opened, https only, at most 500 characters, empty for typed wording; it is a claim by the computer. `reason` is at most 500 characters.
- `setup` and `started` events carry `about`: `{ email, deviceType, manufacturer, model, windows, build, groupTag, touchdownVersion }`.
- Records: container `policy-records`, `<yyyy>/<MM>/<recordId>.json` and `.html`. The relay makes the record number. A repeated delivery must not make a second record.
- Each report may carry `sentUtc` (when the device sent it, UTC), so the relay can measure how wrong the device's clock is. Optional.
- The user name in a report is only what the device claims. Records and audit events keep it next to the primary user Intune has for that device, and say whether they match.
- Old clients without the new fields must keep working.

## House rules
- Plain words in everything a person reads. No jargon.
- `Client` runs on Windows PowerShell 5.1 and stays plain ASCII. `Relay` and `LiveView` run on PowerShell 7. Tests use Pester 3.4.0 style. Keep each file's line endings.
- Never turn off "client certificate required" on the relay. No secrets on devices or in files.
- Device certificates prove the computer, not the person. Treat everything a device sends as untrusted.
- No changes to Azure, Entra, Intune or VMs. No sign-ups, purchases, commits or pushes. No personal or tenant details in web searches.
- Do not copy code from Autopilot Monitor.
