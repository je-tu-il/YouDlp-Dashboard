# Mises à jour de YouDlp Dashboard : yt-dlp, ffmpeg/ffprobe, deno, puis l'application elle-même.
# Chaque fichier est téléchargé à côté, vérifié, puis seulement échangé : une coupure ne casse rien.
param(
    [ValidateSet("all", "engine", "ytdlp", "app")][string]$Mode = "all",
    [Parameter(Mandatory)][string]$BinDir,
    [Parameter(Mandatory)][string]$DataDir,
    [string]$Version = "0.0.0",
    [string]$Edition = "Standalone",
    [switch]$Dev
)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$repo = "je-tu-il/YouDlp-Dashboard"
$statusFile = Join-Path $DataDir "run\update.txt"
$logFile = Join-Path $DataDir "db\update.log"
$utf8 = New-Object Text.UTF8Encoding $false
$state = [ordered]@{}
$problems = @()
New-Item -ItemType Directory -Force $BinDir, (Split-Path $statusFile), (Split-Path $logFile) | Out-Null

function Status($h) {
    foreach ($k in $h.Keys) { $state[$k] = "$($h[$k])" -replace "[\r\n]+", " " }
    $txt = ($state.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join "`n"
    for ($i = 0; $i -lt 10; $i++) { try { [IO.File]::WriteAllText($statusFile, $txt, $utf8); return } catch { Start-Sleep -Milliseconds 80 } }
}
function Log($m) {
    try {
        if ((Test-Path $logFile) -and (Get-Item $logFile).Length -gt 200KB) { Get-Content $logFile -Tail 200 | Set-Content "$logFile.tmp" -Encoding utf8; Move-Item "$logFile.tmp" $logFile -Force }
        [IO.File]::AppendAllText($logFile, "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $m`r`n", $utf8)
    } catch {}
}
function Get-File($url, $out) {
    # WebClient : bien plus rapide et sobre en mémoire qu'Invoke-WebRequest sous PowerShell 5
    for ($try = 1; ; $try++) {
        $wc = New-Object Net.WebClient
        $wc.Headers["User-Agent"] = "YouDlp-Dashboard"
        try { $wc.DownloadFile($url, $out); return } catch { if ($try -ge 3) { throw }; Start-Sleep (2 * $try) } finally { $wc.Dispose() }
    }
}
function Works($exe, $arg) {
    if (-not (Test-Path $exe)) { return $false }
    try { $ErrorActionPreference = "Continue"; $null = & $exe $arg 2>$null; return $LASTEXITCODE -eq 0 } catch { return $false }
}
function Swap($new, $dst) {
    # Un exe en cours d'exécution ne peut pas être écrasé, mais il peut être renommé
    $old = "$dst.old"
    Remove-Item $old -Force -ErrorAction SilentlyContinue
    if (Test-Path $dst) { Move-Item $dst $old -Force }
    try { Move-Item $new $dst -Force } catch { if (Test-Path $old) { Move-Item $old $dst -Force }; throw }
    Remove-Item $old -Force -ErrorAction SilentlyContinue
}
function Age($f) { ((Get-Date) - (Get-Item $f).LastWriteTime).TotalDays }
function Step($label, [scriptblock]$do) {
    try { & $do } catch { $script:problems += $label; Log "$label : $($_.Exception.Message)" }
}

$yt = Join-Path $BinDir "yt-dlp.exe"; $ptr = Join-Path $BinDir "yt-dlp.txt"; $ff = Join-Path $BinDir "ffmpeg.exe"; $fp = Join-Path $BinDir "ffprobe.exe"; $deno = Join-Path $BinDir "deno.exe"
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("youdlp_" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory $tmp | Out-Null

function Update-YtDlp {
    # Canal nightly : c'est là que les correctifs YouTube arrivent en premier.
    # Version dépaquetée : démarre en 1 à 2 s, contre 5 à 10 s pour l'exe unique qui s'extrait à chaque lancement.
    # Un dossier par version + un fichier pointeur : l'échange est instantané, même pendant un téléchargement.
    $cur = if (Test-Path $ptr) { ([IO.File]::ReadAllText($ptr)).Trim() } else { "" }
    $ok = $cur -and (Works (Join-Path $BinDir "$cur\yt-dlp.exe") "--version")
    Status @{ phase = $(if ($Mode -ne "ytdlp" -and ($ok -or (Works $yt "--version"))) { "optional" } else { "ytdlp" }); text = "Vérification de yt-dlp" }
    $r = [Net.HttpWebRequest]::Create("https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/latest")
    $r.AllowAutoRedirect = $false; $r.UserAgent = "YouDlp-Dashboard"; $r.Timeout = 15000
    $resp = $r.GetResponse(); $latest = ($resp.Headers["Location"] -split "/")[-1]; $resp.Close()
    if ($latest -notmatch '^\d{4}(\.\d+)+$') { throw "version distante illisible" }
    if ($ok -and $cur -eq "yt-dlp-$latest") { return }

    Status @{ text = "Installation de yt-dlp $latest" }
    $base = "https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download/$latest"
    Get-File "$base/yt-dlp_win.zip" "$tmp\yt.zip"
    Get-File "$base/SHA2-256SUMS" "$tmp\sums"
    $want = (Select-String -Path "$tmp\sums" -Pattern '^([0-9a-f]{64})\s+\*?yt-dlp_win\.zip$').Matches[0].Groups[1].Value
    if ((Get-FileHash "$tmp\yt.zip" -Algorithm SHA256).Hash -ne $want) { throw "archive yt-dlp corrompue" }
    $dir = Join-Path $BinDir "yt-dlp-$latest"
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory("$tmp\yt.zip", $dir)
    if (-not (Works "$dir\yt-dlp.exe" "--version")) { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue; throw "yt-dlp ne démarre pas" }
    [IO.File]::WriteAllText($ptr, "yt-dlp-$latest", $utf8)
    # Ménage : les anciennes versions, sauf celle qui travaille encore (elle partira la fois suivante)
    Get-ChildItem $BinDir -Directory | Where-Object { $_.Name -match '^yt-dlp-\d{4}\.' -and $_.Name -ne "yt-dlp-$latest" } | ForEach-Object {
        $exe = Join-Path $_.FullName "yt-dlp.exe"
        if (-not (Get-Process yt-dlp -ErrorAction SilentlyContinue | Where-Object Path -eq $exe)) { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Log "yt-dlp $cur -> $latest"
}

function Update-Deno {
    # Moteur JavaScript exigé par yt-dlp pour YouTube
    if ((Works $deno "--version") -and ($Mode -ne "all" -or (Age $deno) -lt 60)) { return }
    Status @{ phase = $(if (Test-Path $deno) { "optional" } else { "deno" }); text = "Installation du moteur JavaScript" }
    $url = "https://github.com/denoland/deno/releases/latest/download/deno-x86_64-pc-windows-msvc.zip"
    Get-File $url "$tmp\deno.zip"
    Expand-Archive "$tmp\deno.zip" "$tmp\deno" -Force
    $n = "$tmp\deno\deno.exe"
    if (-not (Works $n "--version")) { throw "deno ne démarre pas" }
    (Get-Item $n).LastWriteTime = Get-Date
    Swap $n $deno
    Log "deno installé"
}

function Update-Ffmpeg {
    $okF = Works $ff "-version"; $okP = Works $fp "-version"
    if ($okF -and $okP -and ($Mode -ne "all" -or (Age $ff) -lt 120)) { return }
    # Avec ffmpeg seul on peut déjà télécharger : ffprobe arrive en arrière-plan
    Status @{ phase = $(if ($okF) { "optional" } else { "ffmpeg" }); text = "Installation de ffmpeg" }
    $base = "https://github.com/yt-dlp/FFmpeg-Builds/releases/latest/download"
    $zip = "ffmpeg-master-latest-win64-gpl.zip"
    Get-File "$base/$zip" "$tmp\ff.zip"
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $z = [IO.Compression.ZipFile]::OpenRead("$tmp\ff.zip")
    try {
        foreach ($n in "ffmpeg.exe", "ffprobe.exe") {
            $e = $z.Entries | Where-Object { $_.Name -eq $n } | Select-Object -First 1
            [IO.Compression.ZipFileExtensions]::ExtractToFile($e, "$tmp\$n", $true)
            if (-not (Works "$tmp\$n" "-version")) { throw "$n ne démarre pas" }
            (Get-Item "$tmp\$n").LastWriteTime = Get-Date
        }
    } finally { $z.Dispose() }
    Swap "$tmp\ffmpeg.exe" $ff
    Swap "$tmp\ffprobe.exe" $fp
    Log "ffmpeg et ffprobe installés"
}

function Update-App {
    Status @{ phase = "app"; text = "Recherche d'une nouvelle version" }
    $rel = Invoke-RestMethod "https://api.github.com/repos/$repo/releases/latest" -Headers @{ "User-Agent" = "YouDlp-Dashboard" } -TimeoutSec 20
    $latest = $rel.tag_name -replace '^v', ''
    Status @{ latest = $latest }
    if ([version]$latest -le [version]$Version -or $Dev) { return }
    $asset = $rel.assets | Where-Object { $_.name -eq "YouDlp-Dashboard-$Edition.exe" } | Select-Object -First 1
    if (-not $asset) { throw "fichier absent de la version $latest" }
    if ($asset.digest -notmatch '^sha256:([0-9a-f]{64})$') { throw "empreinte absente de la version $latest" }
    $want = $Matches[1]
    $out = Join-Path $DataDir "run\YouDlp-Dashboard-$latest.exe"
    if (-not (Test-Path $out) -or (Get-FileHash $out).Hash -ne $want) {
        Status @{ text = "Téléchargement de la version $latest" }
        Get-ChildItem (Join-Path $DataDir "run") -Filter "YouDlp-Dashboard-*.exe" | Remove-Item -Force -ErrorAction SilentlyContinue
        Get-File $asset.browser_download_url "$out.part"
        if ((Get-FileHash "$out.part").Hash -ne $want) { Remove-Item "$out.part" -Force; throw "empreinte incorrecte" }
        Move-Item "$out.part" $out -Force
        Log "application $Version -> $latest prête"
    }
    Status @{ ready = $out }
}

try {
    if ($Mode -ne "app") { Step "yt-dlp" { Update-YtDlp } }
    if ($Mode -in "all", "engine") { Step "deno" { Update-Deno }; Step "ffmpeg" { Update-Ffmpeg } }
    if ($Mode -in "all", "app") { Step "application" { Update-App } }
} finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }

if ($problems) { Status @{ phase = "error"; text = "Échec pour : $($problems -join ', '). Nouvel essai automatique plus tard." } }
else { Status @{ phase = "done"; text = "Tout est à jour" } }
Log "Vérification terminée ($Mode)$(if ($problems) { ', échecs : ' + ($problems -join ', ') })"
