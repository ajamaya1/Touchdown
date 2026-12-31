# Notes: Setup Your Mac

Read on December 20, 2026, version 1.16.2, from the script itself: https://github.com/setup-your-mac/Setup-Your-Mac

## What it does

| Part | How Setup Your Mac does it | Touchdown |
|---|---|---|
| Side panel | Computer name, username, asset tag, department, building, room, position, comment | Yes, filled in from the computer instead of typed by the person |
| Welcome form | Asks for name, email, computer name, asset tag, room, building, department, position | Not needed. Windows already knows who signed in |
| Internet speed | Tests the connection and estimates how long setup will take | The window shows connected or not. Live and Metrics show the network in use. No speed test |
| Help button | Support phone, email, chat, website, hours, plus system version, serial number and start time | Support line and "Copy details" |
| Window | Centered, always on top, rest of the screen blurred | Right side, can be moved, work can go on |
| Finish | Can wait, close, log out, restart or shut down. Restart is the default | Closes. Nothing is restarted |
| Failure | Second window that names what failed | Marked in red in the list, with the reason when Intune's logs have it, and a button to open a ticket |
| Keeps the Mac awake | Yes, until setup ends | No |
| Reports | Teams or Slack link is handed to the Mac | Goes through Azure, so no link is on the computer |

## Worth borrowing later

1. A help area with phone, email and hours.
2. Keep the computer awake while setup is going on.
3. An optional "Restart now" button at the end.
4. Department and office. Windows does not hold these, so they would have to come from Entra through Azure.
