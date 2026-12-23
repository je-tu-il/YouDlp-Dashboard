# Ouvre une fenêtre de navigateur dédiée sur YouTube et enregistre la session dans db\cookies.txt.
# La session est enregistrée quand la personne ferme la fenêtre.
# Fonctionne avec Edge, Chrome ou Brave, sans Python ni extension. Code retour 0 = connecté.
param([Parameter(Mandatory)][string]$DataDir, [int]$TimeoutSec = 900, [string]$Browser = "")
$ErrorActionPreference = "Stop"
$userDir = Join-Path $DataDir "db\yt_auth_profile"
$out = Join-Path $DataDir "db\cookies.txt"

function Find-Browser {
    $names = "brave.exe", "chrome.exe", "msedge.exe"
    $paths = @($Browser, $env:BRAVE_PORTABLE_EXE)
    # Le profil existant a été créé par un navigateur précis : on reprend le même si possible
    $memo = Join-Path $DataDir "db\login_browser.txt"
    if (Test-Path $memo) { $paths += (Get-Content $memo -TotalCount 1) }
    foreach ($n in $names) { foreach ($r in "HKCU:", "HKLM:") { $k = "$r\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\$n"; if (Test-Path $k) { $paths += (Get-ItemProperty $k).'(default)' } } }
    $paths += "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe", "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe"
    foreach ($p in $paths) { if ($p) { $p = $p.Trim('"'); if (Test-Path $p) { [IO.File]::WriteAllText($memo, $p); return $p } } }
    return $null
}
function Send-Cdp($ws, $json) {
    # Délais bornés avec Wait(ms) : un jeton d'annulation .NET peut bloquer quand le navigateur se ferme
    $none = [Threading.CancellationToken]::None
    if (-not $ws.SendAsync([ArraySegment[byte]][Text.Encoding]::UTF8.GetBytes($json), 'Text', $true, $none).Wait(5000)) { throw "navigateur fermé" }
    $ms = New-Object IO.MemoryStream; $buf = New-Object byte[] 65536
    do {
        $t = $ws.ReceiveAsync([ArraySegment[byte]]$buf, $none)
        if (-not $t.Wait(5000) -or $t.Result.MessageType -eq 'Close') { throw "navigateur fermé" }
        $ms.Write($buf, 0, $t.Result.Count)
    } until ($t.Result.EndOfMessage)
    [Text.Encoding]::UTF8.GetString($ms.ToArray()) | ConvertFrom-Json
}
function Save-Cookies($cookies) {
    $lines = @("# Netscape HTTP Cookie File")
    foreach ($c in $cookies) {
        if ($c.domain -notmatch '(^|\.)(youtube|google)\.com$') { continue }
        $exp = [long][Math]::Max(0, [double]$c.expires)
        $lines += ($c.domain, $(if ($c.domain.StartsWith(".")) { "TRUE" } else { "FALSE" }), $c.path, $(if ($c.secure) { "TRUE" } else { "FALSE" }), $exp, $c.name, $c.value) -join "`t"
    }
    [IO.File]::WriteAllText("$out.tmp", ($lines -join "`n") + "`n", (New-Object Text.UTF8Encoding $false))
    Move-Item "$out.tmp" $out -Force
}

$exe = Find-Browser
if (-not $exe) { exit 2 }
New-Item -ItemType Directory -Force $userDir | Out-Null
$l = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback, 0); $l.Start(); $port = $l.LocalEndpoint.Port; $l.Stop()
$start = "https://accounts.google.com/ServiceLogin?service=youtube&continue=https://www.youtube.com/"
$proc = Start-Process $exe -PassThru -ArgumentList "--user-data-dir=`"$userDir`"", "--remote-debugging-port=$port", "--no-first-run", "--no-default-browser-check", "--disable-background-mode", "--new-window", $start

$end = (Get-Date).AddSeconds($TimeoutSec); $ws = $null; $last = $null
try {
    while (-not $ws -and (Get-Date) -lt $end -and -not $proc.HasExited) {
        try {
            $url = (Invoke-RestMethod "http://127.0.0.1:$port/json/version" -TimeoutSec 2).webSocketDebuggerUrl
            $ws = New-Object Net.WebSockets.ClientWebSocket
            if (-not $ws.ConnectAsync([Uri]$url, [Threading.CancellationToken]::None).Wait(5000)) { throw "pas prêt" }
        } catch { $ws = $null; Start-Sleep -Milliseconds 500 }
    }
    $id = 0
    while ($ws -and $ws.State -eq 'Open' -and (Get-Date) -lt $end) {
        $id++
        $r = Send-Cdp $ws "{`"id`":$id,`"method`":`"Storage.getCookies`"}"
        $names = @($r.result.cookies | Where-Object { $_.domain -match 'youtube\.com$' } | ForEach-Object { $_.name })
        if ($names -contains "LOGIN_INFO" -or ($names -contains "SID" -and $names -contains "SAPISID")) {
            # On garde la dernière session vue ; la fenêtre reste ouverte (captcha, choix du compte)
            $last = $r.result.cookies
        }
        # Fenêtre fermée : le navigateur peut survivre en arrière-plan, on ne l'attend pas
        $id++
        $t = Send-Cdp $ws "{`"id`":$id,`"method`":`"Target.getTargets`"}"
        if (-not @($t.result.targetInfos | Where-Object { $_.type -eq "page" })) {
            $id++; $null = Send-Cdp $ws "{`"id`":$id,`"method`":`"Browser.close`"}"
            break
        }
        Start-Sleep 2
    }
} catch {}
if ($last) { Save-Cookies $last; exit 0 }
if (-not $proc.HasExited) { $null = $proc.CloseMainWindow() }
exit 1
