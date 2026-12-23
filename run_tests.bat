@echo off
chcp 65001 >nul
cd /d "%~dp0"
set "GITSH=%ProgramFiles%\Git\bin\sh.exe"
if not exist "%GITSH%" (echo Git pour Windows est requis pour lancer les tests. & exit /b 1)
"%GITSH%" tests/run.sh
