#NoEnv
#NoTrayIcon
; Faux yt-dlp pour les tests : note chaque appel et imite les réponses utiles sans contacter YouTube.
conf := ""
Loop, %0%
    if (InStr(%A_Index%, ".conf"))
        conf := %A_Index%
FileRead, c, *P65001 %conf%
RegExMatch(c, "--batch-file ""(.*?)""", b)
FileRead, url, % StrReplace(b1, "\\", "\")
url := Trim(url, " `r`n")
FileAppend, %url%`n, %A_ScriptDir%\calls.log
out := FileOpen("*", "w", "UTF-8-RAW"), err := FileOpen("**", "w", "UTF-8-RAW")
if (InStr(c, "--flat-playlist")) {
    if (InStr(url, "PLvide"))
        err.Write("ERROR: [youtube:tab] The playlist does not exist.`n")
    else
        out.Write("{""id"":""AAAAAAAAAA1"",""title"":""Un \u00e9t\u00e9"",""duration"":60,""uploader"":""Cha\u00eene"",""playlist_title"":""Ma liste""}`n{""id"":""aaaaaaaaaa1"",""title"":""Deux"",""duration"":61,""uploader"":""X"",""playlist_title"":""Ma liste""}`n{""id"":""AAAAAAAAAA1"",""title"":""Un"",""duration"":60}`n{""id"":""GGGGGGGGGGG"",""title"":""[Private video]"",""duration"":null}`n")
    ExitApp
}
if (InStr(url, "BOTBOTBOTB1")) {
    err.Write("ERROR: [youtube] BOTBOTBOTB1: Sign in to confirm you’re not a bot. Use --cookies`n")
    ExitApp, 1
}
if (InStr(url, "PRIVATEVID1")) {
    err.Write("ERROR: [youtube] PRIVATEVID1: Private video. Sign in if you've been granted access`n")
    ExitApp, 1
}
if (InStr(url, "SLOWSLOWSL1")) {
    Loop, 100 {
        out.Write("PROG| " A_Index ".0%|1.50MiB/s|00:10|20.00MiB|NA|avc1|none|" A_Index * 209715 "|20971520|NA|137`n"), out.__Handle
        out.Read(0)
        Sleep, 200
    }
}
RegExMatch(url, "([\w-]{11})$", id), RegExMatch(c, "-P ""home:(.*?)""", d), RegExMatch(c, "--print-to-file "".*?"" ""(.*?)""", r)
ext := InStr(c, "--audio-format mp3") ? "mp3" : "mp4", path := StrReplace(d1, "\\", "\") "\" id ".faux." ext
FileAppend, données, %path%
FileAppend, % "{""id"":""" id """,""title"":""Titre " id " | \u00e9"",""duration"":12,""uploader"":""Cha\u00eene"",""filepath"":""" StrReplace(path, "\", "\\") """}`n", % StrReplace(StrReplace(r1, "\\", "\"), "%%", "%"), UTF-8-RAW
