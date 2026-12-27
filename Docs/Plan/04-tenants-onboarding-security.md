# Many tenants: sign-in, onboarding and data protection

**Start with each organization running Touchdown in its own Azure, set up by one guided command that creates the sign-in, builds the relay and uploads the Intune script.** This is what the code already does for one tenant, it keeps customer data out of your hands, and it avoids the hardest security problem, which is proving which tenant a computer belongs to. Build a hosted version later, as a small pilot, only after the certificate tests in section 3 and the code changes in section 4 pass.

Written 26 December 2026. Nothing was changed in Entra, Intune or Azure. Numbers like [4] point to the sources at the end. "Not confirmed" means no official page was found that says so.

## 1. Hosted or self-hosted

| | Self-hosted (each customer's Azure) | Hosted (your Azure) |
|---|---|---|
| Who holds names, serial numbers and policy records | The customer | You, for everyone |
| If the relay is broken into | One organization is affected | Every organization could be |
| Which tenant is this computer in? | Simple: the relay only looks in its own Intune | Needs the checks in section 3 |
| App registration | Really created in the customer's tenant | Yours, shared. The customer gets an enterprise app |
| What the customer needs | An Azure subscription and an admin for the set-up | An admin to approve permissions |
| Cost | Customer pays, about $13 a month (README figure) | You pay, then have to charge or absorb it |
| Updates | Each customer runs the update | You update once |
| Your duties | Publish safe, signed releases | Also support, incident notices, contracts, backup and deletion |

**First step.** Turn today's three scripts into one guided set-up, and prove it end to end in the test tenant, with the owner's approval before it runs. During that test, record what a real device certificate contains (section 3). That answers the biggest hosted question at almost no extra cost.

A public website is still useful at this stage: instructions, downloads and a checklist editor that runs in the browser. It needs no sign-in and holds no customer data.

## 2. Sign-in and permissions

### What "automatic app registration" can mean

- **Self-hosted:** the set-up script really does create an app registration in the customer's tenant. `Deploy-TouchdownRelay.ps1` already does this. Only that tenant can sign in.
- **Hosted:** there is one registration, in your tenant. When a customer approves it, Entra creates a *service principal* in their tenant [1]. They see it under Enterprise applications, not App registrations. No registration is created for them, and the website should say so.

### Hosted: use three small apps, not one big one

| App | Permission | Type | Who can approve | How sensitive |
|---|---|---|---|---|
| **Touchdown** (website sign-in) | `openid`, `profile` | Signed-in person | A user, if the tenant allows it, or an admin | Low |
| **Touchdown Device Check** (relay) | `DeviceManagementManagedDevices.Read.All` | App, always on | Privileged Role Administrator [2] | **High.** Reads every Intune device, including names, serials and users |
| **Touchdown Setup** (optional) | `DeviceManagementScripts.ReadWrite.All` | Signed-in admin | Cloud Application Administrator or higher [2], plus an Intune role that allows scripts | **Very high.** Scripts can run as SYSTEM on every computer |

Separate apps let a customer remove Setup or Device Check without breaking sign-in.

Not requested, on purpose:

- **Groups.** Reading them needs `GroupMember.Read.All`. Upload the script unassigned and let the admin choose the group in Intune. This also stops set-up from reaching every computer by accident.
- **`DeviceManagementConfiguration.ReadWrite.All`.** The script pages also list it, but it is broader [3][4].
- **`DeviceManagementApps.ReadWrite.All`.** Only needed if the Win32 app is uploaded too. The current `-Upload` switch asks for it. **Nothing uploads the platform script today, so that part has to be built.**
- **`Application.ReadWrite.All` and `AppRoleAssignment.ReadWrite.All`** for the hosted service. Microsoft warns that the second lets an app give itself more access [5].

### Self-hosted: what the set-up asks for

| Step | Permission (as the signed-in admin) | After set-up |
|---|---|---|
| Create sign-in for the live page | `Application.ReadWrite.All` (high) | Not needed |
| Let the relay read Intune devices | `AppRoleAssignment.ReadWrite.All` (very high) | Not needed |
| Upload the platform script | `DeviceManagementScripts.ReadWrite.All` (very high) | Only for updates |
| Build in Azure | Owner on the resource group | Not needed |
| Relay, always on | `DeviceManagementManagedDevices.Read.All` on its managed identity (high) | **Stays** |

These approvals attach to Microsoft's shared Graph PowerShell app and can outlive the set-up. The script should finish by listing what was approved and showing how to remove it.

### Can Intune access be temporary?

**Writing: yes.** Use the signed-in admin's permission, ask for it only on the upload screen, do not ask for `offline_access`, and never store the token. By default an access token lasts 60 to 90 minutes [6]. The approval itself does *not* expire, so the last set-up screen must ask the admin to delete the Setup app. A deleted enterprise app is suspended for 30 days, then removed for good [7].

Send the admin through normal sign-in and tell them to leave "Consent on behalf of your organization" unticked. The `/adminconsent` link approves for the whole tenant.

**Reading: no.** The relay checks devices for as long as it runs.

**No-permission choice:** always offer "Download the script and upload it yourself".

**Two-admin approval.** If a customer uses Intune's Multi Admin Approval for scripts, a second admin must approve the upload, and this covers calls made through Graph too [8]. The page needs a "waiting for your second admin" state. Never suggest they exclude Touchdown.

**Beta.** The script upload and assign calls are documented under Graph beta, which can change more often [3][4].

### Roles on the website

Define app roles in the registration. The customer assigns them to people or groups, and they arrive in the `roles` part of the sign-in [9].

| Role | Can do |
|---|---|
| `Viewer` | See live setups |
| `RecordReader` | Also open policy acceptances and reasons for declining (HR) |
| `Admin` | Also edit the checklist, messages and channels, export and leave |

- Refuse anyone with no role. Do not rely on the "assignment required" switch, because the customer controls it.
- Identify people by tenant ID plus object ID (`tid` + `oid`). Microsoft says never to use email or username to decide access [10].
- **App Service sign-in does not check which tenant a person came from** when the app is multi-tenant. Its built-in allow list stops at 10 tenants [11]. Our code must check `tid` against the customer list on every request.
- Ask customers to require multifactor sign-in with their own Conditional Access rules.

### No stored passwords

The two hosted apps that act on their own can trust a user-assigned managed identity instead of a secret. This works across tenants if the identity and the registration are in the same tenant [12]. Self-hosted already uses managed identities.

### Publisher verification

This is needed for hosted. Without it, admins see an unverified publisher, and many users cannot approve the app when risk-based consent is on. It is free, but needs a verified Microsoft AI Cloud Partner Program account, a work account with multifactor sign-in, and a publisher domain that is not `onmicrosoft.com` [13]. So the domain and business account come first. The badge confirms who the publisher is. It says nothing about security quality.

## 3. Which tenant does this computer belong to?

### What the Intune certificate proves

| Question | Answer |
|---|---|
| Did Microsoft Intune issue it? | Yes, if the chain leads to the pinned Intune certificates |
| Does the caller hold the private key? | Yes, the secure connection proves it. App Service passes the certificate on but **does not check it** [14] |
| Which device? | The name on the certificate is a device ID. The relay already uses it to look up the Intune device |
| **Is it one of our customers?** | **No.** The issuer is named "Microsoft Intune MDM Device CA", with no customer name. Any organization's Intune computer, including an attacker's trial tenant, should pass the issuer check |
| Which tenant? | Probably. Independent researchers report a tenant ID in extension `1.2.840.113556.5.14`, a device ID in `.5.4` and an Intune account ID in `.5.6` [15][16]. **Not confirmed by Microsoft** |
| Still managed today? | No. The relay does not check revocation. The Intune lookup covers this |
| Company-owned, healthy, or used by the named person? | No |
| Is the key locked to that computer? | Not always. Researchers have seen keys held in software [15]. Microsoft's enrollment attestation checks TPM protection, but virtual machines cannot attest [17] |

### Today's relay is safe for one tenant only

`Invoke-TdIngest` checks the issuer, then looks the device up in *its own* Intune. A stranger's computer is not there, so it is refused. That lookup, not the certificate, is what keeps strangers out.

Hosted breaks this if done carelessly. Two designs to avoid:

- **Trusting a tenant ID in the report or web address.** The sender can type anything.
- **Searching every customer's Intune until one matches.** It is slow, and it turns an error into a wrong match.

### The checks a hosted relay needs, in order

1. "Client certificate required" stays on, with no excluded paths. Test that a made-up `X-ARR-ClientCert` header from outside is refused.
2. The chain leads to pinned Intune certificates, and the *direct* issuer matches a pinned thumbprint, not just a name.
3. Read the device ID from the name and from `.5.4`. They must match.
4. Read the tenant ID from `.5.14`. If it is missing, repeated or unreadable, refuse.
5. The generated script carries a customer address, such as `/t/<random id>/api/events`. It is only a claim. The tenant it points to must be active and must equal the tenant in the certificate.
6. **The deciding check:** using that customer's approval, ask *that tenant's* Intune for the device ID. Accept only an exact match.
7. From here on, the tenant comes only from these checks, never from the report. If the report's serial number differs from Intune's, use Intune's and log it.
8. Limit reports per device and per tenant. If Graph is down, answer "try later". Never let a report in unchecked.

The rule behind this: **the undocumented tenant field may only say no. The documented Intune lookup is what says yes.**

### Testing the idea against an attacker

| Attack | Result |
|---|---|
| Real certificate from the attacker's tenant, victim's address | Refused at step 5, and again at step 6 |
| Attacker gets a false tenant ID into their certificate | Refused at step 6: their device ID is not in the victim's Intune |
| Attacker can choose *both* the tenant ID and the device ID | **Gets in** if they know a real device ID. This depends on Intune setting the device ID itself, which is not confirmed |
| Key stolen from a real computer, or an admin on that computer | **Gets in as that one computer** until it is removed from Intune (up to 10 more minutes because of the cache) or the certificate expires |
| Personal computer the victim's Intune allowed to enroll | Accepted. Check `managedDeviceOwnerType`, and advise blocking personal enrollment |

The third row matters because Windows enrollment starts with a certificate request *made by the computer* [18]. The public page does not say which fields Intune ignores or replaces.

### Tests before any hosted pilot

Use two test tenants and computers we own.

1. Compare certificates from both. Confirm the issuer is the same and that `.5.14` and `.5.4` match each tenant and device. Include a virtual machine, a physical computer and a renewed certificate.
2. Send tenant B's certificate to tenant A's address. Expect a refusal at step 5, then at step 6 with step 5 switched off.
3. Enroll with a request that asks for a different name and extensions. Confirm Intune ignores them. Ask Microsoft Support to confirm in writing.
4. Remove a device from Intune and time how long until it is refused.

If test 3 fails, do not launch hosted. The fallback is a second proof that does not rely on the certificate, such as a one-time code per device delivered by Intune.

**Also plan for:** the pinned certificates changing. The issuing certificate in our `intune-ca.pem` ends in September 2028, and older devices may use an earlier one. Keep several at once and warn on unknown issuers. Government and China clouds need separate work.

## 4. Keeping tenants apart

These parts of today's code would mix customers if hosted as is:

| Today | Risk | Change |
|---|---|---|
| `Get-TdLiveRun` returns every row, and any signed-in person passes | Everyone sees everyone | Tenant is a required input, taken from `tid`. No default |
| `Live/run.ps1` takes any run ID in `?log=` | Opens another tenant's log | Look up only inside the signed-in tenant |
| `$script:HookCache` holds one webhook list | **Tenant A's messages go to tenant B's channel** | Store and cache by tenant |
| `$script:DeviceCache` is keyed by device ID only | Wrong device record | Key by tenant and device |
| `Runs` is keyed by device ID | Mixed storage | Separate storage for each customer |
| Queue messages carry no tenant | Worker cannot tell whose it is | Add the verified tenant and check it again |
| History has no customer column | Mixed history | Separate workspace. `TenantId` is already taken: in Log Analytics it means the *workspace* [19] |
| Any `https` webhook is accepted | A customer could aim our server at internal addresses | Allow only known Teams, Slack and ITSM hosts. No redirects |

**Storage.** Give each customer a storage account. Microsoft rates that as high isolation, and separate containers in a shared account as medium [20]. It also makes deletion clean. The shared relay can still reach them all, so this limits mistakes, not a full break-in. A customer who needs more should self-host.

**Logs.** Give each customer a Log Analytics workspace. Keep our own service log separate, holding a random customer number and error codes, not names or serials.

**Live page.** Never send the tenant from the browser. Return "not found", not "not allowed", for another tenant's record. Add automated tests that try every address as the wrong tenant, and block release if one passes.

**Support access.**

- None by default. The customer's `Admin` turns it on, picks 1, 4 or 24 hours, and can end it early.
- Read-only, by a named person using multifactor sign-in. Policy records are excluded unless ticked separately.
- Every view is written to a log the customer can see.
- Emergency access needs two people and a notice to the customer.
- Azure Customer Lockbox covers *Microsoft's* engineers, not ours [21].

## 5. Protecting the data

### What is stored

Names, work emails, device names, serial numbers, app results, log lines, and policy decisions with reasons. A decline reason can be sensitive. This is personal data.

### Encryption, keys, backup and deletion

| Area | Already there | To add |
|---|---|---|
| **In transit** | HTTPS only, TLS 1.2 or newer, device certificates, FTP off | Allow TLS 1.3 and test it with client certificates. Keep the relay out of SSL inspection |
| **At rest in Azure** | AES-256, always on, FIPS 140-2 compliant [22]. Shared keys and public blobs are off | Nothing needed for the basics |
| **At rest on laptops** | Files under `C:\ProgramData\Touchdown` | Recommend BitLocker. Remove unsent data after a set time |
| **Encryption keys** | Microsoft manages and rotates them | Offer customer-managed keys later if asked. For tables and queues this must be chosen when the storage account is **created** [23]. For Log Analytics it needs a dedicated cluster of at least 100 GB a day [24], so do not promise it |
| **Secrets** | Webhook addresses in Key Vault. Nothing on laptops | Purge protection, one vault per customer, alerts on unusual reads |
| **Rotation** | Managed identities need none | Webhooks yearly and whenever an admin leaves. Our own keys at least every two years, as Microsoft advises [25]. Signing certificate before it expires |
| **Backup** | One region, three copies (`Standard_LRS`), which is not a backup | Daily export of checklist, settings and records to a second account. Blob soft delete. Practice a restore every quarter |
| **Keeping data** | Live page shows 7 days, but the `Runs` table is never cleaned. History kept 365 days | Delete live rows after 30 days. Customer picks history length |

### Deletion has limits, so say so

- A deleted Log Analytics workspace can be recovered for 14 days unless it is deleted permanently [26].
- Purging one person from the logs can take up to 30 days [27].
- A deleted Key Vault stays recoverable for 7 to 90 days. Ours is set to 30. Purge protection means nobody can shorten it [28].
- **A locked retention rule on policy records cannot be removed or shortened, even by an administrator** [29]. Lock only when the customer asks, and show the end date first. Until then "delete everything" is not possible.

### Matching controls

**Using matching controls is not certification.** ISO 27001 certification means an accredited auditor reviewing how your organization is run. NIST does not certify products against these documents. Microsoft's Azure certificates cover Azure, not Touchdown. Say "designed to support", never "ISO certified" or "NIST compliant".

| What we do | NIST SP 800-53 Rev 5 [30] | SP 800-171 Rev 3 [31] | CSF 2.0 [32] | ISO 27001:2022 Annex A [33] |
|---|---|---|---|---|
| Encrypt in transit | SC-8, SC-8(1), SC-13 | 03.13.08, 03.13.11 | PR.DS-02 | 5.14, 8.24 |
| Encrypt at rest | SC-28, SC-28(1) | 03.13.08 | PR.DS-01 | 8.24 |
| Manage keys and secrets | SC-12, IA-5 | 03.13.10, 03.05.12 | PR.AA-01 | 5.17, 8.24 |
| Pin Intune certificates and check devices | IA-3, SC-17 | 03.05.02 | PR.AA-03 | 8.5 |
| Sign-in and roles | IA-2, IA-8, AC-2, AC-3 | 03.05.01, 03.05.03, 03.01.01, 03.01.02 | PR.AA-03, PR.AA-05 | 5.15, 5.18, 8.3, 8.5 |
| Smallest permissions, limited support access | AC-5, AC-6 | 03.01.04, 03.01.05 | PR.AA-05 | 8.2 |
| Keep tenants apart | AC-4, SC-4 | 03.01.03, 03.13.04 | PR.AA-05 | 8.3 |
| Logs, and protecting them | AU-2, AU-9, AU-12 | 03.03.01, 03.03.03, 03.03.08 | PR.PS-04 | 8.15 |
| Backup and restore tests | CP-9 | 03.08.09 | PR.DS-11 | 8.13 |
| Keep and delete data | SI-12, MP-6 | 03.14.08, 03.08.03 | ID.AM-08 | 8.10, 5.33, 5.34 |
| Signed code and checked input | CM-14, SI-7, SI-10 | No direct match claimed | PR.DS-01 | 8.26 |
| Use of Azure, and leaving | SA-9 | 03.16.03 | GV.SC-10 | 5.23 |

An assessor should confirm this table before a customer relies on it.

## 6. Onboarding screens

### Self-hosted (build first)

One command opens a guided window. Nothing changes until screen 4.

1. **Before you start.** You need an Azure subscription, an Intune license and the right admin. Shows the monthly cost. Button: *Check my access*.
2. **Sign in.** Shows the tenant name and asks: *Is this the right organization?* The admin types its name to continue.
3. **Your choices.** Region, company name, colors, time zone, how long to keep history, who can open the live page.
4. **Review and approve.** Lists every item to be created and every permission, in plain words, marking which stay. Buttons: *Build it*, *Save the plan for my security team*.
5. **Building.** Live progress. Safe to run again if it stops.
6. **Check a computer.** Gets the Intune certificates. This replaces running `Export-IntuneCa.ps1` by hand. Ship known certificates with each release and use a computer only to confirm them.
7. **Your Intune script.** Made for this tenant, under Intune's 200 KB limit [34], and signed if a certificate was given. Buttons: *Upload for me* or *Download*. **It is not assigned to anyone.**
8. **Connect Teams or Slack.** Optional, with a test message.
9. **Try one computer.** Assign to a small test group. The page turns green when the first report arrives, or says why it was refused.
10. **Tidy up.** Shows the temporary approvals and how to remove them. Saves a summary.

An Intune script is not tracked by the setup screen, so setup can finish while it is still running [35]. Keep the Win32 app as the dependable route.

### Hosted (later)

1. **Sign in with Microsoft.** The first person sees only their own tenant's name. No data is shown.
2. **Prove you are an admin.** Approving Device Check proves it. The tenant comes from the signed-in token, and must match the tenant that approved. Use a one-time `state` value. **Never trust the `tenant=` value in the return address.**
3. **Agree to terms.** Data region, how long data is kept, data processing agreement.
4. **Approve device check.** Explains the one permission that stays.
5. **Choose people** for the three roles, in Entra.
6. **Edit the checklist**, starting from a template.
7. **Get the script:** *Download* (first choice), or *Upload for me*, which asks for the Setup approval only now.
8. **Remove the Setup app.** The page checks that it has gone.
9. **Test one computer**, then finish.

## 7. Leaving

**Order matters:** stop the computers first, or they keep sending.

1. Unassign and delete the Intune script and app. Computers that already have Touchdown need the uninstall command.
2. *Export my data*: checklist, history and policy records with their fingerprints.
3. **Self-hosted:** run the remove command. It lists the resource group, app registration and permissions, and asks the admin to type the organization name. Locked policy records are named, with their end dates.
4. **Hosted:** an `Admin` asks to leave, and a second admin confirms if there is one. New reports are refused at once.
5. Wait 7 days in case it was a mistake. The customer can skip this.
6. Delete storage, workspace, vault and settings. Backups expire within 30 days.
7. The customer deletes the Touchdown enterprise apps. This ends our access whatever we do.
8. Send a deletion statement: what went, when, what remains and until when. Keep only the customer number, dates and that statement.

If a customer removes our approval without leaving, stop accepting reports, tell their contacts, and delete after 30 days.

## 8. The five most serious threats

| # | Threat | What stops it | What is left |
|---|---|---|---|
| 1 | **A changed checklist or release runs programs on customers' computers.** The checklist is more than wording: `fix.open` with `arguments` starts programs, `autoOpen` presses that button by itself, and `startTasks` starts scheduled tasks | The online checklist may change words, links and timing only. Ignore `fix`, `autoOpen`, `startTasks` and script checks unless they match the copy built into the package. Sign releases. Two people approve each one. Never keep script upload permission | A stolen signing key. Keep it in a hardware-backed store |
| 2 | **One tenant posts as another** | Section 3, above all the lookup in the claimed tenant | Unconfirmed certificate behavior, and stolen device keys |
| 3 | **One tenant sees another's data** through a missed filter or shared cache | Section 4: tenant required everywhere, separate storage, wrong-tenant tests | A flaw in the shared relay |
| 4 | **The hosted service is broken into**, giving device lists for all customers | No stored secrets, read-only permission, separate Setup app, no standing support access, alerts. Self-hosting removes this | It remains the main cost of hosting |
| 5 | **A customer admin is tricked or taken over**: a fake Touchdown approval page, or a stolen admin account | Verified publisher, one known website address, publish the real app IDs, short permission list, multifactor sign-in, Multi Admin Approval | People can still approve a fake |

**Threat 1 needs action now, even for one tenant.** The shared rules already move the checklist online, with SYSTEM fetching it. Checking that the file is well formed does not make those fields safe.

## 9. Order of work

1. Limit which checklist fields can change online (threat 1).
2. One-command set-up with script upload, tidy-up and remove. Test in the test tenant after approval.
3. Record certificate facts during that test.
4. Clean up old live rows, add backup and purge protection.
5. Publish signed releases and a public site that holds no data.
6. **Decide on hosted.** Go only if the section 3 tests pass, publisher verification is done, section 4 is built, an outside security test is clean, and someone owns support and incidents.
7. Pilot with two or three friendly tenants using test devices.

**Decisions for the owner:** whether to be responsible for other organizations' personal data at all; which business and domain will publish the app; how long to keep history by default; and whether policy records are ever locked.

## 10. Not confirmed

- Microsoft documentation for the tenant and device extensions, or a promise that they will stay.
- Whether Intune ignores a name or extension asked for by the computer.
- That one issuing certificate is shared by all commercial tenants. The generic name suggests it, but we have only seen one tenant's file.
- Microsoft's statement that a client-sent `X-ARR-ClientCert` header is always removed. The page says App Service adds it.
- ISO control names come from a public summary, not the paid standard.
- Hosted running cost, and Azure limits on storage accounts and workspaces for many customers.
- Legal needs, such as a data processing agreement. Ask a lawyer.

## Sources

Official pages were read on 26 December 2026 unless marked.

1. Multi-tenant apps and consent: https://learn.microsoft.com/en-us/entra/identity-platform/howto-convert-app-to-be-multi-tenant
2. Who can approve: https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/grant-admin-consent
3. Create a platform script: https://learn.microsoft.com/en-us/graph/api/intune-shared-devicemanagementscript-create?view=graph-rest-beta
4. Assign a platform script: https://learn.microsoft.com/en-us/graph/api/intune-shared-devicemanagementscript-assign?view=graph-rest-beta
5. Graph permissions: https://learn.microsoft.com/en-us/graph/permissions-reference and device lookup: https://learn.microsoft.com/en-us/graph/api/intune-devices-manageddevice-get?view=graph-rest-1.0
6. Token lifetimes: https://learn.microsoft.com/en-us/entra/identity-platform/configurable-token-lifetimes
7. Delete an enterprise app: https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/delete-application-portal
8. Multi Admin Approval: https://learn.microsoft.com/en-us/intune/fundamentals/role-based-access-control/multi-admin-approval and with Graph: https://learn.microsoft.com/en-us/intune/fundamentals/role-based-access-control/multi-admin-approval-graph-api
9. App roles: https://learn.microsoft.com/en-us/entra/identity-platform/howto-add-app-roles-in-apps
10. Checking who signed in: https://learn.microsoft.com/en-us/entra/identity-platform/claims-validation
11. App Service sign-in: https://learn.microsoft.com/en-us/azure/app-service/configure-authentication-provider-aad
12. Managed identity instead of a secret: https://learn.microsoft.com/en-us/entra/workload-id/workload-identity-federation-config-app-trust-managed-identity
13. Publisher verification: https://learn.microsoft.com/en-us/entra/identity-platform/publisher-verification-overview
14. Client certificates in App Service: https://learn.microsoft.com/en-us/azure/app-service/app-service-web-configure-tls-mutual-auth
15. *Independent research, not Microsoft:* https://msendpointmgr.com/2024/10/12/unpacking-the-microsoft-intune-mdm-certificate/
16. *Independent research, not Microsoft:* https://call4cloud.nl/2022/07/the-tenantid-from-toronto/
17. Enrollment attestation: https://learn.microsoft.com/en-us/intune/device-enrollment/windows/attestation
18. How Windows asks for its certificate: https://learn.microsoft.com/en-us/windows/client-management/federated-authentication-device-enrollment
19. Log Analytics standard columns: https://learn.microsoft.com/en-us/azure/azure-monitor/logs/log-standard-columns
20. Storage for many tenants: https://learn.microsoft.com/en-us/azure/architecture/guide/multitenant/service/storage
21. Customer Lockbox: https://learn.microsoft.com/en-us/azure/security/fundamentals/customer-lockbox-overview
22. Storage encryption: https://learn.microsoft.com/en-us/azure/storage/common/storage-service-encryption
23. Customer keys for tables and queues: https://learn.microsoft.com/en-us/azure/storage/common/account-encryption-key-create
24. Customer keys for Log Analytics: https://learn.microsoft.com/en-us/azure/azure-monitor/logs/customer-managed-keys
25. Key rotation: https://learn.microsoft.com/en-us/azure/key-vault/keys/how-to-configure-key-rotation
26. Delete a workspace: https://learn.microsoft.com/en-us/azure/azure-monitor/logs/delete-workspace
27. Personal data in logs: https://learn.microsoft.com/en-us/azure/azure-monitor/logs/personal-data-mgmt
28. Key Vault soft delete: https://learn.microsoft.com/en-us/azure/key-vault/general/soft-delete-overview
29. Locked retention: https://learn.microsoft.com/en-us/azure/storage/blobs/immutable-storage-overview
30. NIST SP 800-53 Rev 5: https://csrc.nist.gov/publications/detail/sp/800-53/rev-5/final (names checked in NIST's catalog: https://github.com/usnistgov/oscal-content/tree/main/nist.gov/SP800-53/rev5)
31. NIST SP 800-171 Rev 3 catalog: https://github.com/usnistgov/oscal-content/tree/main/nist.gov/SP800-171/rev3
32. NIST CSF 2.0 catalog: https://github.com/usnistgov/oscal-content/tree/main/nist.gov/CSF/v2.0
33. *Public summary, not the standard:* https://www.isms.online/iso-27001/annex-a/ and Microsoft on ISO 27001: https://learn.microsoft.com/en-us/compliance/regulatory/offering-iso-27001
34. Intune PowerShell scripts: https://learn.microsoft.com/en-us/intune/device-management/tools/run-powershell-scripts-windows
35. Scripts during the setup screen: https://learn.microsoft.com/en-us/intune/device-enrollment/windows/setup-status-page
