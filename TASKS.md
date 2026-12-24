# Touchdown: your task list

Goal: two test machines go through classic Autopilot and finish Touchdown in your **test** tenant.

Run the commands from the Terminal panel in this session. The line should end in `Touchdown>`. If it doesn't, type `cd Touchdown`. Then start PowerShell 7:

```powershell
pwsh
```

If a step shows an error, stop there and paste it to Claude.

## 1. Gather what you need

- [ ] Test tenant ID and test subscription ID
- [ ] Production tenant ID (only used to block the lab from running there)
- [ ] A test account that is Owner on the subscription and Privileged Role Administrator in Entra
- [ ] A test user with an Intune license and Office
- [ ] The group tag you want for testing

## Any time: look at the window

- [ ] Run this and watch it go from start to finish:

```powershell
powershell -STA -ExecutionPolicy Bypass -File .\Dev\Show-Window.ps1
```

- [ ] Optional: save your company logo as `Client\logo.png`

## 2. Save the Intune certificates

- [ ] Copy `Azure\Export-IntuneCa.ps1` to a laptop that is already in Intune
- [ ] On that laptop, open PowerShell in that folder and run:

```powershell
powershell -ExecutionPolicy Bypass -File .\Export-IntuneCa.ps1
```

- [ ] Copy the `intune-ca.pem` it makes into the `Touchdown` folder on this PC

## 3. Build the Azure side (this starts the cost, roughly $13 a month)

- [ ] Run:

```powershell
.\Azure\Deploy-TouchdownRelay.ps1 -TenantId <test tenant> -SubscriptionId <subscription> -IntuneCaPath .\intune-ca.pem
```

- [ ] Save the relay address, live view address and Key Vault name it prints
- [ ] Open the live view address and check that it asks you to sign in

## 4. Connect Teams

- [ ] In Teams, make a Workflows webhook for a test channel and copy its address
- [ ] Run this, and paste the address when it asks:

```powershell
.\Azure\Set-TouchdownWebhook.ps1 -VaultName <Key Vault name> -Name it-team -Kind teams
```

- [ ] Send a test message:

```powershell
.\Azure\Set-TouchdownWebhook.ps1 -VaultName <Key Vault name> -Name it-team -Test
```

## 5. Get Intune ready

- [ ] Make a dynamic device group with this rule, using your own tag:

```text
(device.devicePhysicalIds -any (_ -eq "[OrderID]:YOUR-TAG"))
```

- [ ] Assign a classic Autopilot profile to that group
- [ ] Make sure Company Portal, Office, Teams and OneDrive reach the test machines. Anything marked required in the checklist must install, or Touchdown never finishes.

## 6. Build and upload Touchdown

- [ ] Run this. The checklist opens first, so fix any items that don't match what you install:

```powershell
.\Build-TouchdownPackage.ps1 -Edit -RelayUrl <relay address> -Upload -TenantId <test tenant>
```

- [ ] In Intune, assign Touchdown to the group from step 5 as **Required**

## 7. Make two test machines

- [ ] Open an administrator window in this same folder:

```powershell
Start-Process pwsh -Verb RunAs -ArgumentList "-NoExit -WorkingDirectory `"$PWD`""
```

- [ ] In that new window, run:

```powershell
.\Lab\New-TouchdownLab.ps1 -TenantId <test tenant> -ProductionTenantId <production tenant> -IsoPath <your ISO> -GroupTag <test tag> -Count 2 -VMFolder C:\VMs
```

- [ ] If the ISO shows its tag menu, pick **no tag**
- [ ] When a machine says READY, sign in as the test user
- [ ] Check that Touchdown opens, the live view shows the machine, and Teams gets a message

**That's the finish line for the first run.**

## Later, before production

- [ ] Replace the exposed app secret in Entra, and rebuild the ISO at the same time. The ISO stops uploading when the old secret is deleted. Don't share the ISO until this is done.
- [ ] Work through the 10 hand tests: `.\Lab\Test-TouchdownReadiness.ps1 -List`
- [ ] Get a code signing certificate that your laptops trust
- [ ] Ask for Zscaler not to inspect traffic to the relay address
