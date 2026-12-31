# Sends the fixed test message to one place, asked for on the builder page. The queue only says which place, never what to say.
param($Item, $TriggerMetadata)
Import-Module Touchdown.Relay
Send-TdPlaceTest $Item
