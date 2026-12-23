#NoEnv
#SingleInstance Off
#Persistent
#NoTrayIcon
; YouDlp Dashboard, édition Standalone : yt-dlp et ffmpeg sont embarqués dans l'exe.
global EDITION := "Standalone"
#Include %A_ScriptDir%\lib\app.ahk

Install_Tools() {
    if (!A_IsCompiled)
        return
    if (!FileExist(BinDir "\yt-dlp.exe"))
        FileInstall, bin\yt-dlp.exe, %BinDir%\yt-dlp.exe, 0
    if (!FileExist(BinDir "\ffmpeg.exe"))
        FileInstall, bin\ffmpeg.exe, %BinDir%\ffmpeg.exe, 0
}
