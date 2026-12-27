# Instant updates for the live view

Normally the live view checks for news every 3 seconds. With this turned on, changes and log lines appear the moment the relay saves them. It uses a Microsoft service called Azure SignalR.

It is **off** unless you turn it on. It has been tested with a pretend SignalR on one PC and with the free size of the real one.

## How it works

1. A laptop reports to the relay, same as today.
2. The relay saves the report. That is still the real record.
3. When everything is saved and queued, the relay sends the change to SignalR, which passes it to every open live view.

If step 3 fails, the report is already safe. The relay waits 4 seconds at most (2 to sign in, 2 to send), then leaves SignalR alone for a minute.

The top of the page says which way it is working:

| It says | Meaning |
|---|---|
| Live. Updates appear instantly. | Connected to SignalR |
| Updates every 3 seconds. Instant updates are not connected right now. | SignalR is having trouble. The page works the old way and keeps trying |
| Live. Updates every 3 seconds. | Instant updates are off |

While connected, the page still checks storage every 10 seconds, in case something was missed.

## Cost and limits

| | Free | Standard |
|---|---|---|
| Price | $0 | $1.61 a day, about $49 a month |
| Pages open at once | 20 | 1,000 |
| Messages a day | 20,000 | 1,000,000 included, then $1 per million |

Prices are for South Central US, read on December 26, 2026 from the [Azure price list](https://prices.azure.com/api/retail/prices?$filter=serviceName%20eq%20'SignalR'%20and%20armRegionName%20eq%20'southcentralus'). Limits are from the [SignalR pricing page](https://azure.microsoft.com/en-us/pricing/details/signalr-service/).

Start with Free. One change counts once for each open page. Health lines, one every 30 seconds, are not sent instantly. The page picks them up within about 10 seconds. As a rough guess, with 5 pages open and 100 other changes per laptop, Free covers about 40 laptops a day. Past a limit, the page should go back to every 3 seconds. Microsoft's pages don't say exactly what the service does then, so that part is not proven.

A tab nobody looks at for 4 minutes disconnects and catches up when you open it again.

## Who can see it

- Only people who can already open the live view. The page asks for a ticket behind the same Microsoft sign-in.
- The ticket must be used within 5 minutes and only allows listening.
- Laptops never talk to SignalR.
- There are no passwords or keys. SignalR's own access keys are switched off. The relay may only send. The live view hands out listening tickets, and for that it needs the right to a short-lived signing key. The page never sees that key. Someone who took over the live view app itself could use it to send too.
- If you remove someone's access, a page they already have open can keep listening until it disconnects.

## Try it on this PC

```powershell
pwsh -File .\Dev\Start-DevRelay.ps1 -LiveUpdates
```

Open http://localhost:8787/board. To pretend SignalR is down, and then back:

```powershell
Invoke-RestMethod -Method Post http://localhost:8788/dev/down
```

```powershell
Invoke-RestMethod -Method Post http://localhost:8788/dev/up
```

The other kinds of trouble are listed at the top of `Dev\Start-DevSignalR.ps1`.

## Turn it on

Add `-LiveUpdates` to the usual deploy command. You need Owner on the resource group, because it creates two small custom roles.

```powershell
.\Azure\Deploy-TouchdownRelay.ps1 -TenantId <test tenant> -SubscriptionId <id> -IntuneCaPath .\intune-ca.pem -LiveUpdates
```

- Later deploys keep it on by themselves.
- New permissions can take up to 30 minutes to work. Until then the page updates every 3 seconds.
- For the paid size, also add `-LiveUpdatesSku Standard_S1`.
- If Zscaler blocks the connection, the page stays on every 3 seconds. Allow `touchdown-signalr-xxxx.service.signalr.net`.

### Check these the first time, in the test tenant

1. The page says "Live. Updates appear instantly."
2. The relay log has no "Instant update not sent". A 401 or 403 after 30 minutes means a role is wrong.
3. Restart the live view app. The page should recover on its own.
4. Leave a page open for over an hour. It should stay live or reconnect by itself.

## Turn it off

- **Quick:** remove the setting `TOUCHDOWN_SIGNALR` from both apps. They restart and the page goes back to every 3 seconds.
- **Or** deploy again with `-LiveUpdates:$false`.

Neither one deletes SignalR. Free costs nothing to leave. If you chose Standard, delete `touchdown-signalr-xxxx` in the Azure portal to stop paying.
