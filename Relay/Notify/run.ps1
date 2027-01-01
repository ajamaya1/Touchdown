# Sends one message to one Teams or Slack channel, or by email. An error makes the queue try again.
param($Item, $TriggerMetadata)
Import-Module Touchdown.Relay
# From the Watch timer, without a place: this makes one message for each place, once.
if ($Item.Type -eq 'quiet' -and -not $Item.Webhook) { Send-TdQuietItem $Item; return }
if ((Send-TdNotification -Item $Item -QueuedUtc $TriggerMetadata.InsertionTime) -and $Item.Type -notin 'test', 'tvlimit' -and -not $Item.Again) {
    # Record that it was sent. Not for a test, the alert about TV codes (it is not about a computer), or for an alert an administrator sends again. If only this part fails, do not post the message twice.
    try {
        Add-TdQueueMessage -Queue touchdown-history -Message @{ rows = @(@{
            TimeGenerated = [DateTime]::UtcNow.ToString('o'); EventTime = [DateTime]::UtcNow.ToString('o'); EventType = 'notification'
            RunId = $Item.Run.RowKey; DeviceId = $Item.Run.PartitionKey; DeviceName = $Item.Run.DeviceName; Serial = $Item.Run.Serial
            UserName = $Item.Run.User; Detail = "Sent '$($Item.Type)' to $($Item.Webhook)"
        }) }
    } catch { Write-Warning "Sent, but could not record it: $($_.Exception.Message)" }
}
