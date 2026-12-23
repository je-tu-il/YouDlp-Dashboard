# Publie la version de lib\version.ahk depuis ce PC (la CI le fait déjà toute seule à chaque nouvelle version).
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot
if ((Get-Content "$root\lib\version.ahk" -Raw) -notmatch 'APP_VERSION := "(\d+\.\d+\.\d+)"') { throw "Version illisible" }
$tag = "v" + $Matches[1]
$existing = gh release list --repo je-tu-il/YouDlp-Dashboard --limit 100 --json tagName --jq ".[].tagName"
if ($LASTEXITCODE) { throw "GitHub est injoignable, ou gh n'est pas connecté" }
if ($existing -contains $tag) { throw "$tag est déjà publiée : augmente la version dans lib\version.ahk" }
& "$PSScriptRoot\compile.ps1" -Refresh
gh release create $tag "$root\Release\YouDlp-Dashboard-Standalone.exe" "$root\Release\YouDlp-Dashboard-Lite.exe" --repo je-tu-il/YouDlp-Dashboard --target main --title "YouDlp Dashboard $tag" --notes-file "$root\Release\NOTES.md"
if ($LASTEXITCODE) { throw "Publication échouée" }
