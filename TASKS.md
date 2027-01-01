# Touchdown: tasks

What is done, what is next, and what only a real run can prove. This is about version 1.2.0.

## Done

Built, and tested with made-up data and a pretend Azure, Entra, Intune and Teams:

- [x] The window: steps, apps, policy, problems, light and dark, see-through on Windows 11
- [x] The sender: keeps working when a part fails or hangs, counts only the time the computer is on, and never loses a policy answer
- [x] The relay: daily limits, a check of its own health, and the alert "Gone quiet"
- [x] The pages: Live, Metrics, Settings and Wall display, with one shared look
- [x] Alerts in Teams, Slack and email, with one short layout. The daily summary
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

**On a computer**

- [ ] The script from Intune starts before the apps, during device setup
- [ ] A signed script is under 200 KB with your own certificate and logo, and works with the signature check on
- [ ] The see-through window on a real laptop with Windows 11: easy to read over a busy wallpaper, and plain on battery saver
- [ ] The OneDrive step with a real work account: signed in, backed up and syncing
- [ ] Do security tools and the web filter leave Touchdown alone?
- [ ] How long a line takes to reach Live
- [ ] Sleep and Modern Standby do not count as time

**Pages and alerts**

- [ ] The nine alerts look right in Teams, Slack, email and on a phone
- [ ] The lines from Windows' own log come in live: started, each part of the setup screen, green screen, Reseal (also when the computer is off a second later)
- [x] One pre-provisioning that failed on purpose (device setup ran out of time at the apps): the real event names are in `$script:ShellNames`
- [ ] The red screen gives one line and one alert, with the reason, and Retry on that screen counts as a new try
- [ ] Other kinds of failure, like no network, the security chip or enrolling: their names come from Windows' own setup pages and are not seen in a log yet
- [ ] "Pre-provisioning done" goes out once, around the green screen of a pre-provisioned computer, and not in a normal Autopilot
- [ ] "Setup resumed" goes out once when that computer is switched on again, with the right time it was off
- [ ] "Gone quiet" goes out once for a computer that is switched off, and not for one in its box
- [ ] The daily summary arrives at 7 AM, once
- [ ] Wall display on a real screen for some days: how long the sign-in lasts
- [ ] Instant updates with the real SignalR and version 1.2.0

## Later, before production

- [ ] Work through the hand tests: `.\Lab\Test-TouchdownReadiness.ps1 -List`
- [ ] Get a code signing certificate that your computers trust
- [ ] Decide on the policy: must people answer, and are they signed out when they decline?
- [ ] Decide how many days policy records are protected, and whether to lock that rule
- [ ] Fill in `linkSites`, so links in an online checklist only go to your own sites
- [ ] Let IT security read [SECURITY-ARCHITECTURE.md](Docs/SECURITY-ARCHITECTURE.md), with its list of open gaps
- [ ] Tell staff about the approximate location, or turn it off
- [ ] Check that the test ISO has no passwords or app secrets saved in it
- [ ] Follow [Move to production](README.md#move-to-production)
