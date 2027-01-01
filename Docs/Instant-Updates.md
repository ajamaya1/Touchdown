# Instant updates for Live

Normally Live checks for news every 3 seconds. With this turned on, changes and log lines appear the moment the relay saves them. It uses a Microsoft service called Azure SignalR.

It is **off** unless you turn it on. It has been tested with a pretend SignalR on one computer. An earlier version was also tested with the free size of the real one.

## How it works

1. A computer reports to the relay, the same as without instant updates.
2. The relay saves the report. That is still the real record.
3. When everything is saved and queued, the relay sends the change to SignalR, which passes it to every open Live page.

If step 3 fails, the report is already safe. The relay waits 4 seconds at most (2 to sign in, 2 to send), then leaves SignalR alone for a minute.

The foot of the page says which way it is working:

| It says | Meaning |
|---|---|
| Updated 9:41 AM · instant updates are on | Connected to SignalR |
| Updated 9:41 AM · connecting… | The page just opened and is connecting to SignalR |
| Updated 9:41 AM · checks every 3 seconds | Instant updates are off, or SignalR is having trouble. The page keeps trying |
| Updated 9:41 AM · not connected | The page cannot reach Azure. A note at the top says more |

While connected, the page still checks storage every 10 seconds, in case something was missed.

## Cost and limits

| | Free | Standard |
|---|---|---|
| Price | $0 | $1.61 a day, about $49 a month |
| Pages open at once | 20 | 1,000 |
| Messages a day | 20,000 | 1,000,000 included, then $1 per million |

Prices are for South Central US, read on December 26, 2026 from the [Azure price list](https://prices.azure.com/api/retail/prices?$filter=serviceName%20eq%20'SignalR'%20and%20armRegionName%20eq%20'southcentralus'). Limits are from the [SignalR pricing page](https://azure.microsoft.com/en-us/pricing/details/signalr-service/).

Start with Free. One change counts once for each open page. Health lines, one every 30 seconds, are not sent instantly. The page picks them up within about 10 seconds. As a rough guess, with 5 pages open and 100 other changes per computer, Free covers about 40 computers a day. Past a limit, the page should go back to every 3 seconds. Microsoft's pages do not say exactly what the service does then, so that part is not proven.

A tab nobody looks at for 4 minutes disconnects and catches up when you open it again.

## Who can see it

- Only people who can already open Live. The page asks for a ticket behind the same Microsoft sign-in.
- The ticket must be used within 5 minutes and only allows listening.
- Computers never talk to SignalR.
- There are no passwords or keys. SignalR's own access keys are switched off. The relay may only send. The web app hands out listening tickets, and for that it needs the right to a short-lived signing key. The page never sees that key. Someone who took over the web app itself could use it to send too.
- If you take someone off the access list, their page closes the connection at its next request and clears the screen. A page that somebody changed on purpose could keep listening until it disconnects. See gap 16 in [SECURITY-ARCHITECTURE.md](SECURITY-ARCHITECTURE.md#9-accepted-risks-and-gaps).

## Try it on your own computer

```powershell
pwsh -File .\Dev\Start-DevRelay.ps1 -LiveUpdates
```

Open http://localhost:8787/live. To pretend SignalR is down, and then back:

```powershell
Invoke-RestMethod -Method Post http://localhost:8788/dev/down
```

```powershell
Invoke-RestMethod -Method Post http://localhost:8788/dev/up
```

The other kinds of trouble are listed at the top of `Dev\Start-DevSignalR.ps1`.

## Turn it on

Setup does not ask about this. Run the deployment script once with `-LiveUpdates`. You need Owner on the resource group, because it creates two small custom roles. If you have no `intune-ca.pem` in this folder, run `.\Azure\Export-IntuneCa.ps1` first on a computer that is in Intune.

```powershell
.\Azure\Deploy-TouchdownRelay.ps1 -TenantId <test tenant> -SubscriptionId <id> -IntuneCaPath .\intune-ca.pem -LiveUpdates
```

- Later updates keep it on by themselves, also with Setup.
- New permissions can take up to 30 minutes to work. Until then the page updates every 3 seconds.
- For the paid size, also add `-LiveUpdatesSku Standard_S1`.
- If a web filter such as Zscaler blocks the connection, the page stays on every 3 seconds. Allow `touchdown-signalr-xxxx.service.signalr.net`.

### Check these the first time, in the test tenant

1. The foot of the page says that instant updates are on.
2. The relay log has no "Instant update not sent". A 401 or 403 after 30 minutes means a role is wrong.
3. Restart the web app (`touchdown-live-xxxx`). The page should recover on its own.
4. Leave a page open for over an hour. It should stay connected, or reconnect by itself.

## Turn it off

- **Quick:** remove the setting `TOUCHDOWN_SIGNALR` from both apps. They restart and the page goes back to every 3 seconds.
- **Or** run the deployment script again with `-LiveUpdates:$false`.

Neither one deletes SignalR. Free costs nothing to leave. If you chose Standard, delete `touchdown-signalr-xxxx` in the Azure portal to stop paying.
