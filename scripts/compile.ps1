# Compile les deux éditions puis vérifie que chaque exe démarre vraiment. Utilisé en local et par la CI.
#   -Refresh  : reprend d'abord les dernières versions de yt-dlp et ffmpeg à embarquer
#   -Compiler : chemin de Ahk2Exe.exe (AutoHotkey v1), trouvé tout seul sinon
param([switch]$Refresh, [string]$Compiler)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$root = Split-Path $PSScriptRoot
$release = Join-Path $root "Release"
$bin = Join-Path $root "bin"
if ((Get-Content "$root\lib\version.ahk" -Raw) -notmatch 'APP_VERSION := "(\d+\.\d+\.\d+)"') { throw "Version illisible dans lib\version.ahk" }
$version = $Matches[1]

$Compiler = @($Compiler, "$env:ProgramFiles\AutoHotkey\Compiler\Ahk2Exe.exe", "$env:ProgramFiles\AutoHotkey\v1.1\Compiler\Ahk2Exe.exe",
    "E:\App\All\Utilitaire\App\AutoHotkey_1.1.24.02.zip_extrait\Compiler\Ahk2Exe.exe") | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $Compiler) { throw "Ahk2Exe.exe introuvable : installe AutoHotkey v1.1 ou passe -Compiler" }
$base = Join-Path (Split-Path $Compiler) "Unicode 64-bit.bin"
New-Item -ItemType Directory -Force $release, $bin | Out-Null
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("youdlp_build_" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory $tmp | Out-Null

function Put($src, $dst) {
    # Un exe ouvert ne s'écrase pas mais se renomme : l'application en cours continue sans être coupée
    Get-ChildItem (Split-Path $dst) -Filter ((Split-Path $dst -Leaf) + "*.old") | Remove-Item -Force -ErrorAction SilentlyContinue
    if (Test-Path $dst) { Move-Item $dst "$dst.$((Get-Date).Ticks).old" }
    Copy-Item $src $dst
    Get-ChildItem (Split-Path $dst) -Filter ((Split-Path $dst -Leaf) + "*.old") | Remove-Item -Force -ErrorAction SilentlyContinue
}

try {
    # 1. Outils embarqués dans l'édition Standalone
    if ($Refresh -or -not (Test-Path "$bin\yt-dlp.exe")) {
        Write-Host "Téléchargement de yt-dlp..."
        $u = "https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/latest/download"
        (New-Object Net.WebClient).DownloadFile("$u/yt-dlp.exe", "$tmp\yt-dlp.exe")
        (New-Object Net.WebClient).DownloadFile("$u/SHA2-256SUMS", "$tmp\sums")
        $want = (Select-String "$tmp\sums" -Pattern '^([0-9a-f]{64})\s+\*?yt-dlp\.exe$').Matches[0].Groups[1].Value
        if ((Get-FileHash "$tmp\yt-dlp.exe").Hash -ne $want) { throw "yt-dlp.exe corrompu" }
        Put "$tmp\yt-dlp.exe" "$bin\yt-dlp.exe"
    }
    if ($Refresh -or -not (Test-Path "$bin\ffmpeg.exe")) {
        Write-Host "Téléchargement de ffmpeg..."
        (New-Object Net.WebClient).DownloadFile("https://github.com/yt-dlp/FFmpeg-Builds/releases/latest/download/ffmpeg-master-latest-win64-gpl.zip", "$tmp\ff.zip")
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $z = [IO.Compression.ZipFile]::OpenRead("$tmp\ff.zip")
        try { [IO.Compression.ZipFileExtensions]::ExtractToFile(($z.Entries | Where-Object Name -eq "ffmpeg.exe" | Select-Object -First 1), "$tmp\ffmpeg.exe") } finally { $z.Dispose() }
        $null = & "$tmp\ffmpeg.exe" -version; if ($LASTEXITCODE) { throw "ffmpeg ne démarre pas" }
        Put "$tmp\ffmpeg.exe" "$bin\ffmpeg.exe"
    }

    # 2. Compilation dans un dossier temporaire : rien n'est remplacé tant que tout n'est pas vérifié
    foreach ($e in @{ n = "Standalone"; s = "main.ahk" }, @{ n = "Lite"; s = "main_lite.ahk" }) {
        Write-Host "Compilation $($e.n) $version..."
        $exe = "$tmp\YouDlp-Dashboard-$($e.n).exe"
        $p = Start-Process $Compiler -ArgumentList "/in `"$root\$($e.s)`" /out `"$exe`" /icon `"$root\a.ico`" /bin `"$base`"" -PassThru
        if (-not $p.WaitForExit(180000)) { $p.Kill(); throw "Compilation $($e.n) bloquée" }
        if (-not (Test-Path $exe) -or (Get-Item $exe).Length -lt 1MB) { throw "Compilation $($e.n) échouée" }

        # 3. Démarrage réel dans un dossier vierge, comme chez un nouvel utilisateur
        $port = Get-Random -Minimum 20000 -Maximum 40000
        $env:YOUDLP_TEST = "build$port"; $env:YOUDLP_PORT = "$port"; $env:YOUDLP_DATA = "$tmp\data$($e.n)"
        New-Item -ItemType Directory -Force "$tmp\data$($e.n)\db" | Out-Null
        # Un réglage existant évite l'ouverture du navigateur, et les mises à jour n'ont rien à faire ici
        [IO.File]::WriteAllText("$tmp\data$($e.n)\db\settings.ini", "[General]`r`nAutoUpdate=0`r`nClipboardMonitor=0`r`n[Paths]`r`nMP4=$tmp`r`nMP3=$tmp`r`n", [Text.Encoding]::Unicode)
        $p = Start-Process $exe -PassThru
        try {
            $ok = $false
            foreach ($i in 1..60) {
                Start-Sleep -Milliseconds 500
                try {
                    $s = (New-Object Net.WebClient).DownloadString("http://127.0.0.1:$port/api/state")
                    $h = (New-Object Net.WebClient).DownloadString("http://127.0.0.1:$port/")
                    $j = (New-Object Net.WebClient).DownloadString("http://127.0.0.1:$port/app.js")
                    $ok = $s.Contains("`"$version`"") -and $h.Contains("app.js") -and $j.Length -gt 1000
                    break
                } catch { if ($p.HasExited) { break } }
            }
            if (-not $ok) { throw "L'exe $($e.n) ne démarre pas correctement" }
        } finally {
            if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() }
            Remove-Item Env:YOUDLP_TEST, Env:YOUDLP_PORT, Env:YOUDLP_DATA -ErrorAction SilentlyContinue
        }
        Write-Host "  démarre et répond correctement"
    }

    # 4. Mise en place
    foreach ($dir in $release, $root) {
        Put "$tmp\YouDlp-Dashboard-Standalone.exe" "$dir\YouDlp-Dashboard-Standalone.exe"
        Put "$tmp\YouDlp-Dashboard-Lite.exe" "$dir\YouDlp-Dashboard-Lite.exe"
    }
    Put "$tmp\YouDlp-Dashboard-Standalone.exe" "$root\YouDlp-Dashboard.exe"
    if (Test-Path "$release\YouDlp-Dashboard.exe") { Put "$tmp\YouDlp-Dashboard-Standalone.exe" "$release\YouDlp-Dashboard.exe" }
    Write-Host "Version $version prête dans Release\"
} finally {
    for ($i = 0; (Test-Path $tmp) -and $i -lt 10; $i++) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 200 }
}
