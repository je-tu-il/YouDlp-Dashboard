param(
    [string]$Title = "Cookies YouTube expirés ou manquants",
    [string]$Message = "Le tri automatique a basculé sur Faster-Whisper. Clique sur le bouton pour reconnecter YouTube.",
    [string]$ButtonText = "Se connecter à YouTube",
    [string]$ActionUrl = "http://localhost:9000/auth-youtube"
)

[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null

$escapedTitle = [System.Security.SecurityElement]::Escape($Title)
$escapedMsg = [System.Security.SecurityElement]::Escape($Message)
$escapedBtn = [System.Security.SecurityElement]::Escape($ButtonText)
$escapedUrl = [System.Security.SecurityElement]::Escape($ActionUrl)

$actionsXml = ""
if ($ButtonText -and $ActionUrl) {
    $actionsXml = "<actions><action content=`"$escapedBtn`" arguments=`"$escapedUrl`" activationType=`"protocol`" /></actions>"
}

$toastXml = @"
<toast scenario="reminder">
  <visual>
    <binding template="ToastGeneric">
      <text>$escapedTitle</text>
      <text>$escapedMsg</text>
    </binding>
  </visual>
  $actionsXml
</toast>
"@

$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
$xml.LoadXml($toastXml)
$toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
$appId = "{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe"
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show($toast)
