# Saves events to Log Analytics. An error here makes the queue try again.
param($Item, $TriggerMetadata)
Import-Module Touchdown.Relay
Send-TdHistory -Row @($Item.rows)
