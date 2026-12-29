# Guided setup: each organization runs Touchdown in its own Azure

**Decided 26 December 2026.** Other organizations run Touchdown in their own Azure and Microsoft tenant. The owner runs a public website and nothing else: no sign-in, no customer data, no access to anyone's tenant. The reasoning and sources are in [04-tenants-onboarding-security.md](04-tenants-onboarding-security.md).

Status: a plan. Nothing here is built unless the table says so.

## What the admin does

They need an Azure subscription, Intune, and an admin account that can register apps and approve permissions. They run one command in PowerShell 7, `Start-TouchdownSetup.ps1`, and answer its questions. Nothing changes until they approve step 4.

| Step | What happens | Today |
|---|---|---|
| 1. Check | Looks for PowerShell 7, the needed modules, an Azure subscription and the right admin roles. Shows the expected monthly cost | To build |
| 2. Sign in | Shows the organization's name and asks the admin to type it, so nobody builds in the wrong tenant | Partly: the tenant is checked, the name is not shown |
| 3. Choose | Region, time zone, company name, logo, who can open the live page, how long to keep history and policy records | Partly: region and time zone only |
| 4. Review | Lists everything to be created and every permission, marking which ones stay. Can be saved for a security team | To build |
| 5. Build | Creates the app registration, live page sign-in, relay, storage, Key Vault and logs. Safe to run again | Works |
| 6. Certificates | Uses the Intune certificates shipped with the release. A computer in Intune can confirm them | To build: today it is a separate manual step |
| 7. Checklist | Starts from a template. The admin picks apps, the policy (typed or link), and the wording | To build: today it is a file edited by hand |
| 8. Intune script | Makes the script for this tenant, then uploads it or saves it to a file. **It is never assigned to anyone** | Making it works. Uploading is to build |
| 9. Messages | Optional: connect Teams or Slack and send a test | Works, as a separate script |
| 10. Try one | The admin assigns the script to a small test group. Setup waits for the first report, or says why it was refused | To build |
| 11. Tidy up | Lists the temporary permissions and offers to remove those that setup added. Saves a summary | To build |

It is a plain question-and-answer screen in PowerShell first. A proper window can come later without changing what happens underneath.

## The same setup on the website

**Asked for on 28 December 2026. A plan, not built.** The admin opens the public website, signs in with Microsoft, and is walked through the steps above on web pages. Everything is still built in their own Azure and tenant.

To keep the decision that the owner holds no customer data, the setup runs **inside the admin's browser**. The website only sends the pages. The browser talks to Microsoft directly, and the admin's sign-in and answers never reach a server of ours.

| Page | The admin | What the browser does |
|---|---|---|
| 1. Sign in | Signs in with a work account, and checks the organization's name | Asks only for their name |
| 2. Azure | Picks a subscription and region, and sees the monthly cost | Asks for Azure access, then lists subscriptions |
| 3. Build | Reviews the list and approves | Creates storage, relay, live page, Key Vault and logs |
| 4. Policy | Pastes a link, uploads a PDF or Word file, or types the text | Puts it in their own storage. For a link, shows what the person will see |
| 5. Checklist | Picks apps from a template | Saves the checklist in their own storage |
| 6. Alerts | Pastes a Teams or Slack webhook link, or picks a mailbox for email | Saves the link in their own Key Vault, and sends a test |
| 7. Intune | Approves the upload, or downloads the script | Uploads the script. **Never assigns it** |
| 8. Try one | Assigns it to one test computer | Waits for the first report |
| 9. Finish | Gets the address of their own live page | Lists what can be removed again |

Each permission is asked for on the page that needs it, with one sentence that says why. The admin can stop and come back, or use the PowerShell command instead.

### The goal: almost nothing to do

**The owner's goal, 28 December 2026: close to zero-touch for the IT admin.** Every question has an answer filled in, so most admins only approve and choose their policy.

| Filled in for them | How |
|---|---|
| Company name, logo and color | From the organization's Microsoft sign-in branding, if the admin allows it |
| Region and time zone | From the browser. The admin can change both |
| Apps in the checklist | The apps already required in their Intune are offered as a list with ticks |
| Intune certificates | Shipped with each release |
| How long to keep things | The standard: 365 days |
| Names of everything in Azure | Made by the setup |

What stays with the admin, on purpose:

1. **Approving the permissions.** Microsoft asks this, and nobody can skip it for them.
2. **An Azure subscription.** It has a monthly cost, so they choose where it goes.
3. **The policy.** Only the organization knows which one people must accept.
4. **Making a Teams or Slack webhook link,** if they want those alerts. Touchdown asks for no permission in Teams.
5. **Choosing the computers.** The setup never assigns the script by itself, because a mistake would reach every computer.

Reading their Intune apps and branding needs two more read-only permissions while the setup runs. An admin who says no types those answers instead.

What makes this harder than the PowerShell way:

- It needs one shared app registration that belongs to the owner, and approval by each organization. Without Microsoft's publisher verification many admins will be stopped, so the domain and business come first. See [04](04-tenants-onboarding-security.md).
- The site would ask for strong permissions. Someone who broke into it could misuse the sign-in of any admin who visits. It needs signed releases, a strict content security policy, no outside scripts, and an outside security test before anyone else uses it.
- **To prove first:** that a browser may do every step. Uploading code to the two apps and the mailbox permission in Exchange are the doubtful ones. Where it may not, the page gives one command to run in Azure Cloud Shell.

This changes one earlier decision: the website gets a sign-in. It still stores nothing about customers.

## Permissions the admin approves

| Permission | Why | Afterwards |
|---|---|---|
| `Application.ReadWrite.All` | Create the live page's sign-in | Remove |
| `AppRoleAssignment.ReadWrite.All` | Let the relay read Intune, and choose who opens the page | Remove |
| `DeviceManagementScripts.ReadWrite.All` | Upload the script. Not asked for if they upload it themselves | Remove |
| Owner on one Azure resource group | Build the Azure parts | Remove |
| `DeviceManagementManagedDevices.Read.All`, for the relay only | Check that a computer really is in their Intune | **Stays** |

The first three attach to Microsoft's shared Graph PowerShell app, and the organization may already use them for other work. Tidy up must only offer to remove what was not there before setup started.

## Updating and leaving

- **Update:** the same command finds what is there, shows what will change, and keeps the checklist, records and settings.
- **Remove:** `Remove-Touchdown.ps1` lists everything and asks the admin to type the organization's name. It stops the computers first, offers an export, then deletes. Locked policy records cannot be deleted early, so it says which ones remain and until when.

## Releases

- Each release is signed, has a version, a change list and a published fingerprint. Setup checks the fingerprint before it runs anything.
- Two people approve each release once there is a second person.
- Touchdown never updates itself in someone else's tenant.

## The website

The first version has public pages only: what Touchdown does, screenshots, the setup guide, what each permission is for, security and privacy, downloads, release notes, known problems, and how to get help. It can be a simple static site. No sign-in, no forms that collect customer data, no tracking.

## Order of work

1. Finish the current VM testing.
2. Merge the two builds for the next version, then test them on the VMs.
3. Build setup steps 1 to 8 and 10. Prove them by setting up a second, separate copy in the test tenant, with the owner's approval first.
4. Build tidy up, update and remove. Prove remove on that second copy.
5. Have someone who has never seen Touchdown follow the guide. Fix whatever stops them.
6. Publish the website and the first signed release.
7. Invite two or three organizations with test devices, then open it to everyone.

## Needed from the owner before step 6

- A code signing certificate for releases.
- A licence that says how others may use it.
- The domain, and a trademark check on the name.
- Where people get help, and what they can expect.
- A short disclaimer and privacy page, looked over by a lawyer.
