@echo off
chcp 65001 >nul
title Compilation - YouDlp Dashboard
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\compile.ps1"
if errorlevel 1 (echo. & echo La compilation a échoué : les anciens exe sont toujours en place.) else (echo. & echo Relance l'application pour utiliser la nouvelle version.)
pause
