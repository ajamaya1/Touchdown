# Touchdown: tasks

What is done, what is next, and what only a real run can prove. This is about version 1.5.0.

## Done

Built, and tested with made-up data and a pretend Azure, Entra, Intune and Teams:

- [x] The window: steps, apps, policy, problems, light and dark, see-through on Windows 11
- [x] The sender: keeps working when a part fails or hangs, counts only the time the computer is on, and never loses a policy answer
- [x] The relay: daily limits, a check of its own health, and the alert "No contact"
- [x] The pages: Live, Metrics, Configurator and Digital signage, with one shared look
- [x] Live changes only what is new, and the first load does less: the page is sent compressed and kept for 5 minutes, and the first questions go out together. How much faster that is in Azure still has to be measured
- [x] All pages have rounded white or dark surfaces, without blur, shadows or boxes in boxes. Green is done, blue runs, yellow might be an issue, red failed, grey has not started, the same everywhere
- [x] The log on Live shows every line and colors it like CMTrace, instead of a filter. The downloaded file was not opened in CMTrace itself yet
- [x] Nothing on the pages is see-through. Metrics asks for its numbers before the page is complete
- [x] Access is stricter: no made-up object ID as the last admin, no sign-in from another tenant, a log line for a refused record, and a warning when a group gets the admin role. The tenant check was not tried in a real Azure yet
- [x] Short addresses: Live is at `/live` and the TV at `/tv`. `/board` and `/` go to `/live`. Not tried in a real Azure yet, above all `/`
- [x] Live and Metrics use the names of the alerts: Running late, No contact, Setup failed, Ready to work, Finished with problems
- [x] An open row on Live has the stages with their times under a bar with one part for each, apps and scripts at the left, and the log with the source of each line at the right. Not seen with a real computer yet
- [x] The log has every warning and error Windows writes about Autopilot, device management and sign-in, also from before Touchdown started, and more facts about the computer. Not seen on a real laptop yet
- [x] A log line on Live has Details: when it was written and received, and the original text. Download log has them too
- [x] Alerts in Teams, Slack and email, with one short layout. The daily summary
- [x] A report every day, week or month as HTML, Excel, CSV or PDF, set up in the Configurator, with a download. Email places can be added there. Not tried with a real mailbox, Exchange or Excel yet
- [x] Alerts have no emoji, shorter titles and only the lines that help. "Policy accepted" is left out where "Ready to work" says it already. Not seen in a real Teams, Slack or mailbox yet
- [x] Live and the relay know the lines of the new log reader: started again after a red screen, a second pre-provisioning, computers that wait for weeks, errors that are no problem, estimated times. Not tried on a real computer yet
- [x] "Ready to work" only for a clean setup, otherwise "Finished with problems". Alerts wait when Teams, Slack or email is down. Not tried with a real outage yet
- [x] The computer says what was repaired after the finish, for 24 hours with the computer on, so "Ready to work" can follow. Not tried on a real computer yet
- [x] Digital signage on a TV with an 8-digit code, without a Microsoft sign-in. Off by default. Not tried in a real Azure yet
- [x] Digital signage has a line for each computer and one sentence when several fail. A TV keeps access for 1 to 365 days, and an admin can extend it. TVs from before keep their totals. Not tried in a real Azure or on a real TV yet
- [x] The deployment checks more: it waits for answers, finds the right sign-in app, updates the pages before the relay, and reports access that was left behind. An own name for the pages and a delete lock for the records are options. Not tried in a real Azure yet
- [x] Setup: one command to build, update, check and remove everything
- [x] The web app has its own storage. No person keeps rights on files or links
- [x] A signed script stays small enough for Intune

## Next: a first real run in the test tenant

This starts the cost, about $13 a month. If a step shows an error, stop there.

**1. Gather what you need**

- [ ] An account that is Owner on the subscription, and Privileged Role Administrator and Cloud Application Administrator in Microsoft Entra ID
- [ ] A test user with a license for Intune and Microsoft 365 Apps
- [ ] The group tag for testing

**2. Get Intune ready**

- [ ] Make a dynamic device group with this rule, with your own tag:

  ```text
  (device.devicePhysicalIds -any (_ -eq "[OrderID]:YOUR-TAG"))
  ```

- [ ] Assign a classic Autopilot profile to that group
- [ ] Assign Company Portal, Microsoft 365 Apps, Teams and OneDrive to it. A required step on the checklist that never installs keeps Touchdown from finishing

**3. Run Setup**

- [ ] If this computer is not in Intune, run `Azure\Export-IntuneCa.ps1` on one that is, and copy `intune-ca.pem` into the Touchdown folder
- [ ] Double-click `Setup.cmd` and answer the questions
- [ ] Check that the test alert arrived in Teams
- [ ] Add the script in Intune the way Setup shows, and assign it to the group from step 2
- [ ] Turn off SSL inspection for the relay address in your web filter

**4. Set up two test computers**

- [ ] With Hyper-V: see [test machines](Docs/ARCHITECTURE.md#test-machines-in-hyper-v)
- [ ] Sign in as the test user
- [ ] Check that Touchdown opens, Live shows the computer, and the alerts arrive
- [ ] Run `.\Start-TouchdownSetup.ps1 -Check`

**That is the finish line for the first run.**

## What only a real run can prove

**Azure and Setup**

- [ ] A new deployment works from start to finish, with one sign-in, and at the cost Setup shows
- [ ] An update from a version before 1.2.0 moves the lists of people and alert places, and the pages open again within about 10 minutes
- [ ] The rights a script gives to a person work soon enough, and are gone at the end
- [ ] The small roles are enough: saving a link, adding a record, looking up a location, sending a test
- [ ] Going back with `-Package`, removing with `-Remove`, and the email of `-TroubleEmail`
- [ ] Group tags and approximate locations are found, and the address Azure passes on cannot be made up by a computer
- [ ] Groups in Microsoft Entra ID give the right role
- [x] Windows keeps the tenant ID next to the Intune certificate, so Setup can tell which company a computer belongs to. Seen on one real laptop with Windows 11, read as SYSTEM
- [ ] The same, read by a person without admin rights. So far only the rights on the registry key say that this works

**On a computer**

- [ ] The script from Intune starts before the apps, during device setup
- [ ] A signed script is under 200 KB with your own certificate and logo, and works with the signature check on
- [ ] The see-through window on a real laptop with Windows 11: easy to read over a busy wallpaper, and plain on battery saver
- [ ] The OneDrive step with a real work account: signed in, backed up and syncing
- [ ] Do security tools and the web filter leave Touchdown alone?
- [ ] How long a line takes to reach Live
- [ ] How long Live's search for what changed takes in a real Azure table. The log of the web app says it: `the search for what changed took`. Only when it regularly takes over 5 seconds: build an extra table for what changed
- [ ] The original text of log lines (`raw`) reaches Live, and how many lines still have it after a long setup
- [ ] Sleep and Modern Standby do not count as time
- [ ] Standby on a real laptop gives the two standby lines (events 506 and 507)
- [ ] A pre-provisioned computer that was off for days goes on with the same setup
- [ ] How much of the processor the sender uses while the setup screen is busy

**Pages and alerts**

- [ ] The nine alerts look right in Teams, Slack, email and on a phone
- [ ] The lines from Windows' own log come in live: started, each part of the setup screen, green screen, Reseal (also when the computer is off a second later)
- [x] One pre-provisioning that failed on purpose (device setup ran out of time at the apps): the real event names are in `$script:ShellNames`
- [ ] The red screen gives one line and one alert, with the reason, and Retry on that screen counts as a new try
- [ ] Other kinds of failure, like no network, the security chip or enrolling: their names come from Windows' own setup pages and are not seen in a log yet
- [ ] "Pre-provisioning completed" goes out once, around the green screen of a pre-provisioned computer, and not in a normal Autopilot
- [ ] "Setup resumed" goes out once when that computer is switched on again, with the right time it was off
- [ ] "No contact" goes out once for a computer that is switched off, and not for one in its box
- [ ] The daily summary arrives at 7 AM, once
- [ ] The weekly report arrives on its day, once. The Excel file opens without a question, and the email looks right in Outlook
- [ ] `Set-TouchdownMailbox.ps1`: the line from the Configurator, a second run, and `-Remove`. Another mailbox is refused
- [ ] Digital signage on a real screen for some days: how long the sign-in lasts
- [ ] A TV with a code: it opens `/tv` without a sign-in, keeps its cookie after a restart, and goes back to the code when it is removed. Setup's check says that only the addresses for TVs are open
- [ ] Instant updates with the real SignalR and version 1.3.0

## Later, before production

- [ ] Work through the hand tests: `.\Lab\Test-TouchdownReadiness.ps1 -List`
- [ ] Get a code signing certificate that your computers trust
- [ ] Decide on the policy: must people answer, and are they signed out when they decline?
- [ ] Decide how many days policy records are protected, and whether to lock that rule
- [ ] Give Setup your own websites when it asks (`linkSites`), so links in an online checklist only go there
- [ ] Let IT security read [SECURITY-ARCHITECTURE.md](Docs/SECURITY-ARCHITECTURE.md), with its list of open gaps
- [ ] Tell staff about the approximate location, or turn it off
- [ ] Check that the test ISO has no passwords or app secrets saved in it
- [ ] Follow [Move to production](README.md#move-to-production)
