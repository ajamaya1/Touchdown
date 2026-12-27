# Every 15 minutes: is there history or a message that could not be delivered? The live page shows the answer.
param($Timer)
Import-Module Touchdown.Relay
Update-TdTrouble
