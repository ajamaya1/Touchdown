# Website and platform plan

Build one small hosted Touchdown that IT teams join by signing in with their Microsoft work account, starting with a public site and about five invited organizations. Keep "run it in your own Azure" as a second choice for teams that cannot let their data leave. Do not open sign-up to everyone until customer separation has been tested, a business stands behind it, and a lawyer has approved the terms.

Checked December 26, 2026 (US time). Prices are US dollars before tax.

## Short answers

| Question | Answer |
|---|---|
| Do we need a website? | Yes. People need somewhere to read about it, sign up and find the privacy terms. |
| Do we have to buy a domain? | Yes, one. About $12 a year for `.com`. |
| Are the names free? | All ten showed as not registered. |
| Is the platform ours? | Yes, if we host it. That also makes outages, security and other companies' employee data our job. |
| What would Azure cost? | Roughly $55, $150 and $700 a month for 10, 100 and 1,000 organizations. |

## 1. Domain names

Each registry was asked directly. "Not registered" means the registry answered that it has no such name. It does not promise that a seller will offer it, or at what price.

| Name | Result | Registry's exact answer |
|---|---|---|
| endpointtouchdown.com | Not registered | RDAP, HTTP 404 |
| endpointtouchdown.net | Not registered | RDAP, HTTP 404 |
| endpointtouchdown.app | Not registered | RDAP, HTTP 404, "Not Found" |
| endpointtouchdown.dev | Not registered | RDAP, HTTP 404, "Not Found" |
| endpointtouchdown.io | Not registered (by WHOIS) | No RDAP server listed. WHOIS: "Domain not found." |
| touchdownendpoint.com | Not registered | RDAP, HTTP 404 |
| touchdownendpoint.net | Not registered | RDAP, HTTP 404 |
| touchdownendpoint.app | Not registered | RDAP, HTTP 404, "Not Found" |
| touchdownendpoint.dev | Not registered | RDAP, HTTP 404, "Not Found" |
| touchdownendpoint.io | Not registered (by WHOIS) | No RDAP server listed. WHOIS: "Domain not found." |

How this was checked:

- Checked 2026-12-27, 00:39 UTC, using the servers in the [IANA list](https://data.iana.org/rdap/dns.json) dated 2026-12-02.
- `.com` and `.net`: `https://rdap.verisign.com/<ending>/v1/domain/<name>`. `.app` and `.dev`: `https://pubapi.registry.google/rdap/domain/<name>`.
- The IANA list has no RDAP server for `.io`, so RDAP could not answer. The `.io` registry's own WHOIS server, `whois.nic.io`, was used instead. It says its answers are not guaranteed.
- As a control, a well-known registered name was looked up at every ending. All five came back as registered.
- No lookup failed. Alternatives were not checked because none of the names were taken.

**Typical yearly price**

| Ending | First year | Renewal |
|---|---|---|
| .com | $11.81 | $11.81 |
| .net | $12.52 | $12.52 |
| .app | $8.75 | $14.93 |
| .dev | $8.75 | $12.87 |
| .io | $28.12 | $51.80 |

Source: one seller's public price feed, Porkbun (`https://api.porkbun.com/api/json/v3/pricing/get`). Other sellers differ. These are standard prices. **Whether any of the ten has premium pricing is unknown.**

**The owner's pick on 28 December 2026: `touchdownendpoint.com`.** It was not registered when checked on 27 December. Nothing has been bought. The suggestion below was made before that.

**Suggestion:** `endpointtouchdown.com`. It reads naturally, and `.com` is cheap to keep. Add `touchdownendpoint.com` only to stop mix-ups. Look into the name first (next section). Nothing was registered, reserved or put in a cart.

## 2. The name "Touchdown"

These are things to have checked, not legal advice. This was a quick web search. The official US trademark database was not searched.

| Found | Why it matters |
|---|---|
| **TouchDown by NitroDesk**, a work email app for phones. [Symantec bought it in 2014](https://www.pcworld.com/article/439508/symantec-acquires-nitrodesk-for-email-security-on-android.html), and Symantec's business products are now at [Broadcom](https://docs.broadcom.com/doc/touchdown-en). | The closest match: same word, same buyers, close to device management. Whether it is still sold, or its name still protected, was not confirmed. |
| **TOUCHDOWN**, US number 97860224, for advertising and public relations. [One site](https://markinton.com/trademark/touchdown-97860224) lists it as live and owned by TouchdownPR. Read from search results only. | A different field, but the same single word. |
| Older software filings for [TOUCHDOWN](https://trademarks.justia.com/750/17/touchdown-75017636.html) and a [similar one](https://markinton.com/trademark/touchdown-75025835), listed as abandoned or dead. | Probably less of a concern. Confirm in the official record. |

No current product called Touchdown turned up for Windows setup or Intune. "Touchdown" is also a common word, which can make a name harder to protect. Ask a trademark lawyer about "Touchdown" and "Endpoint Touchdown" in the US and wherever customers will be, before spending on a logo.

## 3. The website

### What Autopilot Monitor offers publicly

Read from its public pages only. Nobody signed in and nothing was copied.

| Topic | What it says |
|---|---|
| Sign-up | [Sign in with a Microsoft work account](https://www.autopilotmonitor.com), then add one script in Intune |
| Price | [Free plan, or Pro at 149 euros a month](https://www.autopilotmonitor.com/plans/) before tax, with a 30-day trial |
| Data kept | 90 days free, up to 365 days on Pro |
| Hosting | [Azure in Germany](https://www.autopilotmonitor.com/privacy/), run by a company, glueckkanja AG |
| Privacy terms | Public privacy page, data processing agreement and supplier list. The agreement is accepted at sign-up |
| Promises | [Free plan: as is, no uptime promise](https://www.autopilotmonitor.com/terms/). Pro: [99.5% a month target](https://docs.autopilotmonitor.com/legal/support-and-service-level.md) |
| Code | [Public](https://github.com/okieselbach/AutopilotMonitor). Server parts AGPL-3.0, device parts MIT |
| Run it yourself | No instructions found |
| Status page | None found. It posts service announcements in its docs |

Two lessons: an established company stands behind it, and its free plan sets the price people will expect. Touchdown should lead with what differs: the checklist the employee sees, and the policy acceptance record.

### Which parts we need

| Part | First version | Later |
|---|---|---|
| Public pages | Home, how it works, security, privacy, terms, contact | Pricing, customer stories |
| Sign-up | "Sign in with Microsoft", then we approve each organization | Open to everyone |
| Portal | Live page, checklist editor, message settings, policy records, who has access, download my data, delete my organization | Billing, managing several organizations |
| Docs | Setup, permissions explained, what we collect, fixing problems | Search, videos |
| Status page | One plain page, hosted away from the platform so it works when the platform is down | Automatic updates by email |
| Support | One shared mailbox and a "best effort" promise | Ticket system, paid response times |

**Smallest first version:** five public pages, docs, a waiting list, and the current "run it in your own Azure" setup. This holds nobody else's device data. The hosted portal comes next, for invited organizations only.

## 4. Who is responsible for what

If we host, each customer decides why employee data is collected and we handle it for them. In European law the customer is the "controller" and we are the "processor". We would hold names, work emails, device names, serial numbers, policy decisions and reasons for declining.

| Area | Ours | The customer's |
|---|---|---|
| Employee data | Protect it, use it only as agreed, delete it on request | Have a lawful reason, tell employees |
| Privacy page | Write it and keep it true | Cover Touchdown in their own notice |
| Data processing agreement | Offer it before any data arrives. List suppliers such as Microsoft | Accept it |
| A break-in or leak | Find it, tell customers quickly, help them | Tell authorities and employees where required |
| Outages | Fix, announce, keep backups | Keep Intune working without us |
| Support | The platform and the Touchdown app | Their own employees, Intune and network |
| Policy wording | Store and show exactly what was given | Make sure it is right and enforceable |
| Access | Keep customers apart, log our own access | Choose who signs in, remove leavers |

[European rules](https://gdpr-info.eu/art-28/) require a written contract that covers this, permission before adding suppliers, and deletion or return of data at the end. Whether those rules apply depends on the customers. A lawyer should decide.

If customers run it in their own Azure, they hold the data and own the outages. We are still responsible for the quality and safety of what we publish.

### Needs a lawyer

- [ ] Who owns Touchdown today. Check any employment agreement, and whether work time, equipment or company material was used
- [ ] Name check (section 2)
- [ ] Terms of service, including limits on what we can be made to pay
- [ ] Privacy page, data processing agreement and supplier list
- [ ] Which countries' rules apply, and whether data must stay in a region
- [ ] Policy records: they cannot be changed until a set time is up, but a person or customer may ask for deletion sooner
- [ ] What a click on "Accept" proves, and what we must not claim about it
- [ ] The licence for our code, and the terms of parts written by others (the Do Not Disturb script is MIT licensed and its notices must stay with it)

### Needs an accountant or insurance broker

- [ ] What kind of business to form, and where. Do this before the first outside customer, so the owner is not personally the other side of every agreement
- [ ] Sales tax and VAT if we charge
- [ ] Separate bank account and bookkeeping
- [ ] Insurance quotes: professional mistakes, and cyber incidents. No prices were researched

### Needed from Microsoft

To show a "verified" badge at sign-in, Microsoft wants [a verified partner account and a matching domain](https://learn.microsoft.com/en-us/entra/identity-platform/publisher-verification-overview). It is free. Without it, admins see an unverified publisher and many will stop there. Start early, because it depends on the business and the domain.

## 5. Running costs

### Hosted by us, per month

| Item | 10 orgs | 100 orgs | 1,000 orgs |
|---|---:|---:|---:|
| Servers for devices and portal | $25 (2 x B1) | $113 (2 x P0v3) | $453 (4 x P1v3) |
| Test copy (B1) | $12 | $12 | $12 |
| Website (Static Web Apps Standard) | $9 | $9 | $9 |
| History, sending in | $0 | $0 | $46 |
| History, keeping a year | $0.30 | $3 | $28 |
| Data out | $0 | $0.50 | $83 |
| Email | $0.10 | $1 | $13 |
| Storage, secrets, alerts (allowance) | $6 | $10 | $40 |
| **Total** | **about $55** | **about $150** | **about $700** |
| Per organization | $5.30 | $1.50 | $0.70 |

These are estimates, not test results. Set aside double until there are real numbers.

**Assumptions**

- 25 new computers per organization per month, and 1 MB of history for each.
- History kept for 12 months. The first month is included in the price.
- The live page is open 2 hours per working day, 22 days a month, refreshing every 3 seconds as it does today, at 20 KB each time.
- Two emails per computer. Email size charges are not included.
- 730 hours a month, East US, no discounts.
- Detailed server logs are trimmed. Left as they are, they could add about 94 GB a month at 1,000 organizations, or around $200.
- The server sizes for 100 and 1,000 are judgment. No load test has been done.

**Biggest cost risk: the live page.** At 1,000 organizations it makes about 53 million requests a month, against roughly 10 million from devices. If people leave it open all day, that is four times more. Refresh every 10 seconds and send only what changed before growing past 100.

**Not included:** our time, support, lawyer, accountant, insurance, code signing certificate, security testing, tax, a second region, or protection against floods of traffic. Azure Front Door Premium could help with that last one, at $330 a month before usage.

### Prices used

| Item | Price |
|---|---|
| App Service Linux B1 / P0v3 / P1v3 | $0.017 / $0.0775 / $0.155 an hour |
| Log Analytics | First 5 GB a month free, then $2.30 per GB. Keeping it: $0.10 per GB a month |
| Data out | First 100 GB free, then $0.087 per GB |
| Static Web Apps Standard | $9 a month |
| Email | $0.00025 each |

Source: Microsoft's official [Azure Retail Prices service](https://learn.microsoft.com/en-us/rest/api/cost-management/retail-prices/azure-retail-prices). The normal pricing pages ([App Service](https://azure.microsoft.com/en-us/pricing/details/app-service/linux/), [email](https://azure.microsoft.com/en-us/pricing/details/communication-services/)) showed blanks instead of prices to our reader.

### Hosted or in each customer's Azure?

| | We host | Customer's own Azure |
|---|---|---|
| Azure cost for 10 / 100 / 1,000 | About $55 / $150 / $700, paid by us | About $13 each: $130 / $1,300 / $13,000 in total, paid by them |
| Our own cost | All of the above | About $10 for the website |
| Setup for the customer | Minutes, once built | Needs an Azure subscription and high-level admin rights |
| Who holds employee data | We do | They do |
| Updates | Once, for everyone | Every customer, one at a time |
| If it breaks | Everyone is affected | One customer is affected |
| Legal load on us | High | Lower |

**Choice:** hosted as the main path because sign-up is so much simpler. Keep the other for strict organizations. Use the same code for both, or upkeep doubles.

## 6. First version

```mermaid
flowchart LR
    PC[New Windows computers] -->|Intune certificate| Relay[Relay]
    IT[IT staff] -->|Microsoft sign-in| Portal[Portal and live page]
    Public[Visitors] --> Site[Website and docs]
    Site -->|Sign up| Portal
    Relay -->|Is this device in that customer's Intune?| MS[Customer's Microsoft tenant]
    Relay --> Data[(Data, separated by customer)]
    Portal --> Data
    Data --> Msg[Teams, Slack, email]
    Status[Status page, hosted elsewhere] -.watches.-> Relay
    Status -.watches.-> Portal
```

Use separate addresses, for example `www`, `app` and `relay`. The relay keeps "client certificate required" switched on, so it cannot share an address with pages people open. Its server plan must be [Basic or higher](https://learn.microsoft.com/en-us/azure/app-service/app-service-web-configure-tls-mutual-auth).

### What must change in today's code

Today's version is built for one organization. Hosting it as it stands would mix customers.

| Today | Needed |
|---|---|
| The certificate gives a device number. The relay looks it up in one Intune | The device also says which customer it belongs to. **That claim is not trusted.** The relay looks the device up in that customer's Intune and refuses it if missing |
| The relay's own Azure identity reads our Intune | One shared Microsoft app that each customer approves. Azure can do this [without a stored password](https://learn.microsoft.com/en-us/entra/workload-id/workload-identity-federation-config-app-trust-managed-identity) |
| One `Runs` table keyed by device. The live page reads all recent runs | Customer number at the front of every key, and every read limited to the signed-in customer |
| Remembered devices and channel lists are shared in memory | Kept separately for each customer |
| One channel list, time zone, checklist and Intune certificate list | One of each per customer. The certificate list must cover every customer's issuer |
| Sign-in accepts our tenant only | Any approved work tenant, checked on every request |
| No limits per customer | Limits, so one customer cannot slow everyone |

Putting Front Door ahead of the relay later is not a simple switch. It needs [the Premium plan](https://learn.microsoft.com/en-us/azure/frontdoor/mutual-tls), hands the certificate over in a different form, and the relay must then refuse anyone who goes around it.

### Phases

| Phase | What happens | Move on when |
|---|---|---|
| **0. Ready** | Finish testing the current version. Check the name and who owns the code. Buy the domain. Form the business | Tests pass, and name and ownership are clear |
| **1. Website** | Public pages, docs, waiting list, "run it in your own Azure" | Two outside teams set it up using only the docs |
| **2. Invited hosted pilot** | Build customer separation, sign-in, portal, deletion. Verified publisher. Lawyer-approved terms. About five organizations | An outside tester cannot reach another customer's data. Restore and delete are proven. A month of real cost and load numbers |
| **3. Open sign-up** | Automatic approval, limits, status updates, load test | Support is manageable and costs match the plan |
| **4. Paid plan, if wanted** | Longer history, faster support, uptime promise, billing | Only promise what phase 3 showed we can meet |

No dates are given, because the time depends on who builds it and on outside approvals.

## Decisions for the owner

1. Is this a free community tool, a business, or free first and paid later?
2. Is `endpointtouchdown.com` the name, once checked?
3. Which region holds the data first? One region is simplest.
4. Is the code public, and under which licence?
5. Who answers support and outages when the owner is away?

## Not confirmed

- Premium pricing on any of the ten names.
- The official status of any trademark.
- Whether NitroDesk's TouchDown is still sold.
- Server sizes, message sizes and history per computer. All need real measurements.
- Which privacy laws apply, and what insurance costs.
