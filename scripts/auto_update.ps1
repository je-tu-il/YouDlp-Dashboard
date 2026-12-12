param(
    [string]$BinDir = "",
    [string]$ProjectDir = "",
    [switch]$Force
)
# Mise a jour silencieuse de yt-dlp + ffmpeg, puis recompilation des exe si quelque chose a change.
$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

if (-not $ProjectDir) { $ProjectDir = Split-Path -Parent $PSScriptRoot }
if (-not $BinDir) { $BinDir = Join-Path $ProjectDir "bin" }
$logFile = Join-Path $ProjectDir "db\update.log"
function Log($m) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $m" | Out-File -Append -Encoding utf8 $logFile }

$changed = $false
$ytExe = Join-Path $BinDir "yt-dlp.exe"
$ffExe = Join-Path $BinDir "ffmpeg.exe"
$stateFile = Join-Path $ProjectDir "db\ffmpeg_update.txt"

# --- 1. yt-dlp (canal nightly : correctifs YouTube plus rapides) ---
try {
    if (Test-Path $ytExe) {
        $before = (& $ytExe --version 2>$null)
        & $ytExe --update-to nightly 2>&1 | Out-Null
        $after = (& $ytExe --version 2>$null)
        if ($after -and $before -ne $after) { $changed = $true; Log "yt-dlp $before -> $after" }
    } else {
        Invoke-WebRequest "https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/latest/download/yt-dlp.exe" -OutFile $ytExe -UseBasicParsing
        $changed = $true; Log "yt-dlp telecharge"
    }
    Remove-Item "$ytExe.old" -Force -ErrorAction SilentlyContinue
} catch { Log "yt-dlp erreur: $_" }

# --- 2. ffmpeg (build yt-dlp, verifie tous les 14 jours ou si force) ---
try {
    $due = $Force -or -not (Test-Path $ffExe) -or -not (Test-Path $stateFile) -or ((Get-Date) - (Get-Item $stateFile).LastWriteTime).TotalDays -ge 14
    if ($due) {
        $api = Invoke-RestMethod "https://api.github.com/repos/yt-dlp/FFmpeg-Builds/releases/latest" -Headers @{ "User-Agent" = "YouDlp-Dashboard" }
        $asset = $api.assets | Where-Object { $_.name -eq "ffmpeg-master-latest-win64-gpl.zip" } | Select-Object -First 1
        $stamp = "$($asset.updated_at)"
        $prev = if (Test-Path $stateFile) { (Get-Content $stateFile -Raw).Trim() } else { "" }
        if ($asset -and ($stamp -ne $prev -or -not (Test-Path $ffExe))) {
            $tmp = Join-Path $env:TEMP ("youdlp_ff_" + [guid]::NewGuid())
            New-Item -ItemType Directory $tmp | Out-Null
            $zip = Join-Path $tmp "ff.zip"
            Invoke-WebRequest $asset.browser_download_url -OutFile $zip -UseBasicParsing
            Expand-Archive $zip -DestinationPath $tmp -Force
            $newFf = Get-ChildItem $tmp -Recurse -Filter ffmpeg.exe | Select-Object -First 1
            if ($newFf) {
                for ($i = 0; $i -lt 30; $i++) {
                    try { Copy-Item $newFf.FullName $ffExe -Force -ErrorAction Stop; break } catch { Start-Sleep 5 }
                }
                $changed = $true; Log "ffmpeg mis a jour ($stamp)"
            }
            Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
        Set-Content $stateFile $stamp
    }
} catch { Log "ffmpeg erreur: $_" }

# --- 3. Synchroniser le bin du projet et recompiler ---
$projBin = Join-Path $ProjectDir "bin"
if ((Resolve-Path $BinDir -ErrorAction SilentlyContinue).Path -ne (Resolve-Path $projBin -ErrorAction SilentlyContinue).Path) {
    New-Item -ItemType Directory -Force $projBin | Out-Null
    foreach ($f in @($ytExe, $ffExe)) {
        if (Test-Path $f) {
            $dst = Join-Path $projBin (Split-Path $f -Leaf)
            if (-not (Test-Path $dst) -or (Get-Item $f).Length -ne (Get-Item $dst).Length -or (Get-Item $f).LastWriteTime -gt (Get-Item $dst).LastWriteTime) {
                Copy-Item $f $dst -Force -ErrorAction SilentlyContinue; $changed = $true
            }
        }
    }
}

# Remplace un exe, meme s'il est en cours d'execution (renommage en .old, autorise par Windows)
function Install-Exe($src, $dst) {
    try { Copy-Item $src $dst -Force -ErrorAction Stop; Log "Installe: $dst"; return } catch {}
    try {
        $old = "$dst.old"
        Remove-Item $old -Force -ErrorAction SilentlyContinue
        if (Test-Path $old) { $old = "$dst.$(Get-Date -Format yyyyMMddHHmmss).old" }
        Move-Item $dst $old -Force -ErrorAction Stop
        Copy-Item $src $dst -Force -ErrorAction Stop
        Log "Installe (ancien exe en cours renomme): $dst"
    } catch { Log "Installation impossible: $dst ($_)" }
}

if ($changed -or $Force) {
    $compiler = "E:\App\All\Utilitaire\App\AutoHotkey_1.1.24.02.zip_extrait\Compiler\Ahk2Exe.exe"
    $binBase = "E:\App\All\Utilitaire\App\AutoHotkey_1.1.24.02.zip_extrait\Compiler\Unicode 64-bit.bin"
    if ((Test-Path $compiler) -and (Test-Path (Join-Path $ProjectDir "main.ahk"))) {
        $icon = Join-Path $ProjectDir "a.ico"
        $rel = Join-Path $ProjectDir "Release"
        New-Item -ItemType Directory -Force $rel | Out-Null
        foreach ($p in @(@("main.ahk", "YouDlp-Dashboard-Standalone.exe"), @("main_lite.ahk", "YouDlp-Dashboard-Lite.exe"))) {
            $in = Join-Path $ProjectDir $p[0]
            if (-not (Test-Path $in)) { continue }
            $out = Join-Path $rel $p[1]
            $tmpOut = Join-Path $env:TEMP ("youdlp_build_" + $p[1])
            Start-Process -FilePath $compiler -ArgumentList "/in `"$in`" /out `"$tmpOut`" /icon `"$icon`" /bin `"$binBase`"" -Wait -WindowStyle Hidden
            if (Test-Path $tmpOut) {
                $targets = @($out, (Join-Path $ProjectDir $p[1]))
                if ($p[1] -like "*Standalone*") { $targets += (Join-Path $rel "YouDlp-Dashboard.exe"); $targets += (Join-Path $ProjectDir "YouDlp-Dashboard.exe") }
                foreach ($t in $targets) { Install-Exe $tmpOut $t }
                Remove-Item $tmpOut -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
Log "Termine (changed=$changed)"
exit 0
