; ==============================================================================
; YouDlp Dashboard : démarrage, API locale et menu de la barre des tâches
; Les deux éditions (main.ahk et main_lite.ahk) partagent tout ce code.
; ==============================================================================
SetWorkingDir %A_ScriptDir%
SetBatchLines, -1
FileEncoding, UTF-8
ComObjError(false)

global IsDev := !A_IsCompiled || FileExist(A_ScriptDir "\.git") != ""
global DataDir := Data_Dir()
global BinDir := Bin_Dir()
global ScriptsDir := A_IsCompiled ? DataDir "\run\app" : A_ScriptDir "\scripts"
global WebDir := A_IsCompiled ? DataDir "\run\app" : A_ScriptDir "\www"
global Port := 0
global Pending := ""
global LastSeenAt := 0
global LastMediaAt := 0
global EngineVersion := ""
global LibCache := {rev: -1}
global PickBusy := false

#Include %A_ScriptDir%\lib\version.ahk
#Include %A_ScriptDir%\lib\json.ahk
#Include %A_ScriptDir%\lib\http.ahk
#Include %A_ScriptDir%\lib\links.ahk
#Include %A_ScriptDir%\lib\store.ahk
#Include %A_ScriptDir%\lib\engine.ahk
#Include %A_ScriptDir%\lib\popup.ahk

; --- Instance unique : relancer l'application ouvre simplement le tableau de bord --------------
EnvGet, testTag, YOUDLP_TEST
hMutex := DllCall("CreateMutex", "Ptr", 0, "Int", 1, "Str", "YouDlpDashboardMutexInstance" testTag, "Ptr")
if (A_LastError = 183) {
    waited := false
    if (Has_Arg("--updated") || Has_Arg("--restart")) {
        ; L'ancienne version finit de se fermer
        waited := DllCall("WaitForSingleObject", "Ptr", hMutex, "UInt", 15000) != 258
    }
    if (!waited) {
        FileRead, runPort, %A_Temp%\youdlp_port%testTag%.txt
        Run, % "http://localhost:" (runPort ? runPort + 0 : 9000) "/",, UseErrorLevel
        ExitApp
    }
}

for i, d in ["", "\db", "\run", "\run\app"]
    FileCreateDir, %DataDir%%d%
FileCreateDir, %BinDir%
FileDelete, %DataDir%\run\job_*.*
FileDelete, %DataDir%\run\list_*.*
FileDelete, %A_ScriptFullPath%.old

firstRun := !FileExist(DataDir "\db\settings.ini")
if (A_IsCompiled) {
    FileInstall, www\index.html, %DataDir%\run\app\index.html, 1
    FileInstall, www\app.css, %DataDir%\run\app\app.css, 1
    FileInstall, www\app.js, %DataDir%\run\app\app.js, 1
    FileInstall, www\icon.png, %DataDir%\run\app\icon.png, 1
    FileInstall, www\fonts\inter-latin-56724408.woff2, %DataDir%\run\app\inter.woff2, 1
    FileInstall, scripts\update.ps1, %DataDir%\run\app\update.ps1, 1
    FileInstall, scripts\yt_login.ps1, %DataDir%\run\app\yt_login.ps1, 1
}
Install_Tools()
Orphan_Kill()

Cfg_Load(), Hist_Load(), Errs_Load(), Favs_Load(), Pos_Load(), Queue_Load(), Queue_Save()
if (firstRun)
    Cfg_Set("theme", Cfg.theme)
Startup_Repair()
Tray_Build()

; --- Serveur : port 9000, ou le premier libre ensuite ------------------------------------------
EnvGet, wantPort, YOUDLP_PORT
wantPort := wantPort ? wantPort + 0 : 9000
Loop, 12 {
    ; Au redémarrage, l'ancien processus peut mettre un instant à libérer le port
    try := A_Index <= 4 ? 0 : A_Index - 4
    if (Http_Start(wantPort + try)) {
        Port := wantPort + try
        break
    }
    if (A_Index < 4)
        Sleep, 400
}
if (!Port) {
    MsgBox, 16, YouDlp Dashboard, Impossible d'ouvrir le tableau de bord : aucun port local n'est libre entre %wantPort% et 9008.
    ExitApp
}
FileDelete, %A_Temp%\youdlp_port%testTag%.txt
FileAppend, %Port%, %A_Temp%\youdlp_port%testTag%.txt
Menu, Tray, Tip, YouDlp Dashboard %APP_VERSION%

OnExit("App_Exit")
OnClipboardChange("ClipChanged")
OnMessage(0x200, "Popup_Mouse")
OnMessage(0x202, "Popup_Mouse")
SetTimer, Engine_Tick, 1000
SetTimer, Daily_First, -8000
SetTimer, Upd_Daily, 1800000

if (firstRun || Has_Arg("--open") || Has_Arg("/open") || Has_Arg("-o"))
    Open_Dashboard()
if (Has_Arg("--updated"))
    Notify("YouDlp Dashboard est à jour", "Version " APP_VERSION)
return

; Ctrl+Alt+H : ouvrir le tableau de bord
^!h::Open_Dashboard()

Daily_First() {
    WorkDir_Clean()
    Upd_Daily()
}

Has_Arg(name) {
    global 0
    n = %0%
    Loop, %n%
    {
        v := %A_Index%
        if (v = name)
            return true
    }
    return false
}

; Les données restent à côté de l'exe si elles y sont déjà ; sinon dans le profil de l'utilisateur
Data_Dir() {
    EnvGet, forced, YOUDLP_DATA
    if (forced != "")
        return forced
    if (!A_IsCompiled || InStr(FileExist(A_ScriptDir "\db"), "D"))
        return A_ScriptDir
    EnvGet, base, LOCALAPPDATA
    return base "\YouDlp-Dashboard"
}

Bin_Dir() {
    EnvGet, forced, YOUDLP_BIN
    return forced != "" ? forced : DataDir "\bin"
}

; Un yt-dlp resté seul après un plantage doublerait le téléchargement repris
Orphan_Kill() {
    txt := ReadFile(DataDir "\run\job.pid")
    FileDelete, %DataDir%\run\job.pid
    p := StrSplit(txt, "|")
    if (p[1] && p[2] != "" && Proc_Born(p[1]) = p[2]) {
        pid := p[1]
        RunWait, taskkill.exe /PID %pid% /T /F,, Hide UseErrorLevel
    }
}

Proc_Born(pid) {
    h := DllCall("OpenProcess", "UInt", 0x1000, "Int", 0, "UInt", pid, "Ptr")
    if (!h)
        return ""
    DllCall("GetProcessTimes", "Ptr", h, "Int64*", born, "Int64*", a, "Int64*", b, "Int64*", c)
    DllCall("CloseHandle", "Ptr", h)
    return born
}

App_Exit() {
    ; Le téléchargement en cours reste noté dans current.txt : il reprendra au prochain lancement
    if (Job.active)
        Proc_Kill(Job.proc)
    if (IsObject(UpdProc))
        Proc_Kill(UpdProc)
    Pos_Save()
    App_Release()
}

App_Release() {
    global hMutex
    Http_Stop()
    if (hMutex)
        DllCall("CloseHandle", "Ptr", hMutex), hMutex := 0
}

Open_Dashboard(query := "") {
    Run, http://localhost:%Port%/%query%,, UseErrorLevel
}

Notify(title, text, icon := 1) {
    if (Cfg.notifications)
        TrayTip, %title%, % SubStr(text, 1, 240), 4, %icon%
}

; --- Lancement avec Windows --------------------------------------------------------------------
Startup_Dir() {
    ; Les tests ne doivent jamais toucher au vrai dossier de démarrage
    EnvGet, testing, YOUDLP_TEST
    return testing != "" ? DataDir "\run" : A_Startup
}

; Renvoie le raccourci de démarrage qui pointe vers cette application, quel que soit son nom
Startup_Find() {
    dir := Startup_Dir()
    Loop, Files, %dir%\*.lnk
    {
        FileGetShortcut, %A_LoopFileLongPath%, target,, args
        SplitPath, target, name
        if (target = A_ScriptFullPath || InStr(args, """" A_ScriptFullPath """") || InStr(name, "YouDlp-Dashboard") = 1)
            return {file: A_LoopFileLongPath, target: target}
    }
    return ""
}

Startup_Set(on) {
    while (IsObject(s := Startup_Find()) && A_Index < 6) {
        file := s.file
        FileDelete, %file%
    }
    if (on) {
        ; Hors compilation, le raccourci lance l'interpréteur AutoHotkey avec ce script
        exe := A_IsCompiled ? A_ScriptFullPath : A_AhkPath
        args := A_IsCompiled ? "--silent" : """" A_ScriptFullPath """ --silent"
        dir := Startup_Dir()
        FileCreateShortcut, %exe%, %dir%\YouDlp-Dashboard.lnk, %A_ScriptDir%, %args%, YouDlp Dashboard
    }
    Bump()
    return !ErrorLevel
}

; L'exe a été déplacé : le raccourci de démarrage suit
Startup_Repair() {
    s := Startup_Find()
    if (A_IsCompiled && IsObject(s) && !FileExist(s.target))
        Startup_Set(true)
}

; --- Menu de la barre des tâches ---------------------------------------------------------------
Tray_Build() {
    if (!A_IsCompiled && FileExist(A_ScriptDir "\a.ico"))
        Menu, Tray, Icon, %A_ScriptDir%\a.ico
    Menu, Tray, NoStandard
    Menu, Tray, Icon
    Menu, Tray, Add, Ouvrir le tableau de bord`tCtrl+Alt+H, Tray_Open
    Menu, Tray, Default, Ouvrir le tableau de bord`tCtrl+Alt+H
    Menu, Tray, Click, 1
    Menu, Tray, Add
    Menu, Tray, Add, Dossier des vidéos, Tray_Mp4
    Menu, Tray, Add, Dossier des musiques, Tray_Mp3
    Menu, Tray, Add
    Menu, Tray, Add, Détecter les liens copiés, Tray_Clip
    Menu, Tray, Add, Notifications Windows, Tray_Notif
    Menu, Tray, Add, Lancer au démarrage de Windows, Tray_Startup
    Menu, Tray, Add
    Menu, Tray, Add, Rechercher des mises à jour, Tray_Update
    Menu, Tray, Add, Redémarrer, Tray_Restart
    Menu, Tray, Add, Quitter, Tray_Quit
    Tray_Sync()
}

Tray_Sync() {
    Menu, Tray, % Cfg.clipboardMonitor ? "Check" : "Uncheck", Détecter les liens copiés
    Menu, Tray, % Cfg.notifications ? "Check" : "Uncheck", Notifications Windows
    Menu, Tray, % IsObject(Startup_Find()) ? "Check" : "Uncheck", Lancer au démarrage de Windows
}

Tray_Open:
    Open_Dashboard()
return
Tray_Mp4:
    Run, % OutDir("mp4"),, UseErrorLevel
return
Tray_Mp3:
    Run, % OutDir("mp3"),, UseErrorLevel
return
Tray_Clip:
    Cfg_Set("clipboardMonitor", Cfg.clipboardMonitor ? 0 : 1), Tray_Sync(), Bump()
return
Tray_Notif:
    Cfg_Set("notifications", Cfg.notifications ? 0 : 1), Tray_Sync(), Bump()
return
Tray_Startup:
    Startup_Set(!IsObject(Startup_Find())), Tray_Sync()
return
Tray_Update:
    Upd_Start("all"), Open_Dashboard("#reglages")
return
Tray_Restart:
    Restart()
return
Tray_Quit:
    ExitApp
return

Restart() {
    App_Release()
    if (A_IsCompiled)
        Run, "%A_ScriptFullPath%" --restart
    else
        Run, "%A_AhkPath%" "%A_ScriptFullPath%" --restart
    ExitApp
}

; ==============================================================================
; API LOCALE
; ==============================================================================
App_Route(c, req) {
    p := req.path
    if (req.method = "OPTIONS")
        return Http_Reply(c, "204 No Content", "text/plain", "")
    if (req.method = "GET") {
        if (p = "/" || p = "/history")
            return Http_File(c, WebDir "\index.html", "text/html; charset=utf-8", "", "no-store")
        if (p = "/app.css")
            return Http_File(c, WebDir "\app.css", "text/css; charset=utf-8", "", "no-store")
        if (p = "/app.js")
            return Http_File(c, WebDir "\app.js", "text/javascript; charset=utf-8", "", "no-store")
        if (p = "/icon.png")
            return Http_File(c, WebDir "\icon.png", "image/png", "")
        if (p = "/inter.woff2")
            return Http_File(c, A_IsCompiled ? WebDir "\inter.woff2" : WebDir "\fonts\inter-latin-56724408.woff2", "font/woff2", "", "max-age=604800")
        if (p = "/api/state") {
            LastSeenAt := A_TickCount
            return Http_Json(c, Api_State())
        }
        if (p = "/api/library")
            return Http_Json(c, Api_Library())
        if (p = "/api/settings")
            return Http_Json(c, Api_Settings())
        if (p = "/api/pending") {
            out := IsObject(Pending) ? Links_Json(Pending) : "null"
            Pending := ""
            return Http_Json(c, out)
        }
        if (p = "/api/title") {
            id := Http_Query(req, "id")
            if (!RegExMatch(id, "^[\w-]{11}$"))
                return Http_Reply(c, "400 Bad Request", "text/plain", "id")
            return Title_Get(id, Func("Api_Title").Bind(c))
        }
        if (p = "/api/playlist") {
            list := Http_Query(req, "list")
            if (!RegExMatch(list, "^[\w-]{2,80}$"))
                return Http_Reply(c, "400 Bad Request", "text/plain", "list")
            return Playlist_Get(list, Func("Api_Playlist").Bind(c))
        }
        if (p = "/api/media") {
            LastMediaAt := A_TickCount
            path := StrReplace(Http_Query(req, "file"), "/", "\")
            if (!Media_Allowed(path))
                return Http_Reply(c, "404 Not Found", "text/plain", "Introuvable")
            return Http_File(c, path, Mime(path), req.headers)
        }
    } else if (req.method = "POST") {
        body := Json_Parse(req.body)
        if (!IsObject(body))
            return Http_Reply(c, "400 Bad Request", "text/plain", "JSON attendu")
        if (p = "/api/analyze")
            return Http_Json(c, Links_Json(Links_Extract(body.text, true)))
        if (p = "/api/add" || p = "/")
            return Http_Json(c, Api_Add(body))
        if (p = "/api/position") {
            if (Media_Allowed(body.path))
                Pos_Set(body.path, body.t, body.d), LastMediaAt := A_TickCount
            return Http_Json(c, "{}")
        }
        if (p = "/api/savesettings") {
            Api_SaveSettings(body)
            return Http_Json(c, Api_Settings())
        }
        if (p = "/api/pickfolder") {
            if (!PickBusy)
                SetTimer, % Func("Pick_Folder").Bind(c, body.type), -10
            else
                Http_Json(c, "{}")
            return
        }
        if (p = "/api/action")
            return Http_Json(c, Api_Action(body))
    }
    Http_Reply(c, "404 Not Found", "text/plain", "Introuvable")
}

Api_Title(c, title, author) {
    Http_Json(c, "{" JS("title", title) "," JS("author", author) "}")
}

Api_Playlist(c, res, msg) {
    if (!IsObject(res))
        return Http_Json(c, "{" JS("error", msg) "}")
    out := ""
    for i, e in res.entries
        out .= (i > 1 ? "," : "") "{" JS("id", e.id) "," JS("title", e.title) "," JN("dur", e.dur) "," JS("channel", e.channel) "," JB("gone", e.gone) "," Known_Json("https://www.youtube.com/watch?v=" e.id) "}"
    Http_Json(c, "{" JS("title", res.title) ",""entries"":[" out "]}")
}

Known_Json(url) {
    return JS("mp4", Item_Known(url, "mp4")) "," JS("mp3", Item_Known(url, "mp3"))
}

Links_Json(r) {
    v := "", l := "", o := ""
    for i, x in r.videos {
        t := TitleCache[CaseKey(x.id)]
        v .= (i > 1 ? "," : "") "{" JS("id", x.id) "," JS("url", x.url) "," JS("title", t.title) "," JS("channel", t.author) "," Known_Json(x.url) "}"
    }
    for i, x in r.playlists
        l .= (i > 1 ? "," : "") "{" JS("list", x.list) "," JS("url", x.url) "," JS("video", x.video) "}"
    for i, x in r.others
        o .= (i > 1 ? "," : "") "{" JS("url", x.url) "," Known_Json(x.url) "}"
    return "{""videos"":[" v "],""playlists"":[" l "],""others"":[" o "]," JN("dups", r.dups) "}"
}

; {items:[{url,type,title,quality,sb,force}]} ou, pour les anciennes extensions, {url,type,quality}
Api_Add(body) {
    items := IsObject(body.items) ? body.items : [{url: body.url, type: body.type, title: "", quality: body.quality, sb: body.sponsorBlock}]
    n := {added: 0, queued: 0, busy: 0, have: 0, bad: 0}
    for i, x in items {
        st := Queue_Add(x.url, x.type, x.title, x.quality, x.sb, x.force, false)
        n[st]++
    }
    Queue_Save(), Errs_Save()
    return "{" JN("added", n.added) "," JN("known", n.queued + n.busy) "," JN("have", n.have) "," JN("bad", n.bad) "}"
}

Api_State() {
    j := "{" JN("rev", Rev) "," JS("version", APP_VERSION) ",""job"":"
    if (Job.active) {
        it := Job.item
        j .= "{" JS("key", it.key) "," JS("id", it.id) "," JS("url", it.url) "," JS("title", it.title) "," JS("type", it.type) "," JS("quality", it.quality)
            . "," JN("percent", Round(Job.percent, 1)) "," JS("speed", Job.speed) "," JS("eta", Job.eta) "," JN("etaSec", Round(Job.etaSec, 1)) "," JS("size", Job.size) "," JS("stage", Job.stage) "}"
    } else
        j .= "null"
    j .= ",""queue"":["
    for i, it in Queue
        j .= (i > 1 ? "," : "") "{" JN("uid", it.uid) "," JS("id", it.id) "," JS("url", it.url) "," JS("title", it.title) "," JS("type", it.type) "," JS("quality", it.quality) "}"
    j .= "],""errors"":["
    for i, e in Errs
        j .= (i > 1 ? "," : "") "{" JS("key", ItemKey(e.url, e.type)) "," JS("id", VideoId(e.url)) "," JS("url", e.url) "," JS("title", e.title) "," JS("type", e.type) "," JS("reason", e.reason) "," JS("kind", e.kind) "}"
    j .= "]," JS("hold", HoldUntil && A_TickCount < HoldUntil ? HoldReason : "") "," JB("auth", AuthNeeded) "," JB("authRunning", IsObject(AuthProc)) "," JB("pending", IsObject(Pending)) "," JS("warning", PathWarning)
    ready := Tool("yt-dlp") != "" && Tool("ffmpeg") != "" && (Tool("deno") != "" || Tool("node") != "")
    j .= ",""engine"":{" JB("ready", ready) "," JS("ytdlp", Engine_Version()) "," JB("running", IsObject(UpdProc)) "," JS("phase", UpdStatus.phase) "," JS("text", UpdStatus.text)
        . "," JS("latest", UpdStatus.latest) "," JB("appReady", UpdStatus.ready != "") "," JS("checked", Cfg.lastUpdate) "," JB("dev", IsDev) "}"
    return j "}"
}

Engine_Version() {
    if (EngineVersion = "" && (exe := Tool("yt-dlp")) != "")
        FileGetVersion, EngineVersion, %exe%
    return EngineVersion
}

Api_Settings() {
    ck := DataDir "\db\cookies.txt", ckDate := ""
    if (FileExist(ck))
        FileGetTime, ckDate, %ck%, M
    j := "{"
    for i, k in ["theme", "accent", "syncFile", "pathMP4", "pathMP3", "quality", "audioQuality", "audioLang"]
        j .= JS(k, Cfg[k]) ","
    for i, k in ["sponsorBlock", "clipboardMonitor", "notifications", "autoUpdate", "autoClosePopup", "popupKeys"]
        j .= JN(k, Cfg[k]) ","
    return j JB("startup", IsObject(Startup_Find())) "," JS("cookies", ckDate) "," JS("edition", EDITION) "," JS("dataDir", DataDir) "}"
}

Api_SaveSettings(body) {
    static allowed := {theme: "^(system|light|dark|mist|oled)$", accent: "^(coral|blue|emerald|violet|orange|pink)$", quality: "^(best|\d{3,4})$", audioQuality: "^\d{2,3}k$", audioLang: "^(original|[a-z]{2})$"
        , sponsorBlock: "^[01]$", clipboardMonitor: "^[01]$", notifications: "^[01]$", autoUpdate: "^[01]$", popupKeys: "^[01]$", autoClosePopup: "^\d{1,2}$"
        , pathMP4: "^([a-zA-Z]:\\|\\\\)[^<>""|?*]*$", pathMP3: "^([a-zA-Z]:\\|\\\\)[^<>""|?*]*$", syncFile: "^(([a-zA-Z]:\\|\\\\)[^<>""|?*]*)?$"}
    for k, v in body {
        if (k = "startup")
            Startup_Set(v)
        else if (allowed.HasKey(k) && RegExMatch(v, allowed[k]))
            Cfg_Set(k, v)
    }
    Cfg_CheckFolders()
    Tray_Sync()
    LibCache.rev := -1
    Bump()
}

Pick_Folder(c, type) {
    PickBusy := true
    start := OutDir(type)
    Gui, Pick:New, +AlwaysOnTop +ToolWindow +OwnDialogs
    Gui, Pick:+OwnDialogs
    FileSelectFolder, got, *%start%, 3, % "Dossier des " (type = "mp3" ? "musiques" : "vidéos")
    Gui, Pick:Destroy
    PickBusy := false
    Http_Json(c, "{" JS("path", RegExReplace(got, "\\$")) "}")
}

; --- Bibliothèque ------------------------------------------------------------------------------
Mime(path) {
    static map := {mp4: "video/mp4", m4v: "video/mp4", mov: "video/mp4", webm: "video/webm", mkv: "video/x-matroska", avi: "video/x-msvideo", mp3: "audio/mpeg", m4a: "audio/mp4", opus: "audio/ogg", ogg: "audio/ogg", wav: "audio/wav", flac: "audio/flac"}
    SplitPath, path,,, ext
    return map[ext]
}

; Seuls les médias des dossiers configurés ou de l'historique sont servis, ouverts ou supprimés
Media_Allowed(path) {
    if (path = "" || Mime(path) = "" || InStr(path, "..\") || !FileExist(path))
        return false
    dir := PathDir(path)
    if (dir = OutDir("mp4") || dir = OutDir("mp3"))
        return true
    for i, h in Hist
        if (h.path = path)
            return true
    return false
}

Api_Library() {
    if (LibCache.rev = Rev && A_TickCount - LibCache.at < 30000)
        return LibCache.json
    byPath := {}, byName := {}
    for i, h in Hist {
        byPath[h.path] := h
        SplitPath, % h.path, n
        byName[n] := h
    }
    j := "", seen := {}
    for i, type in ["mp4", "mp3"] {
        dir := RTrim(OutDir(type), "\")
        if (seen[dir])
            continue
        seen[dir] := true
        Loop, Files, %dir%\*.*
        {
            mt := Mime(A_LoopFileName)
            ; Ignore les morceaux temporaires de yt-dlp (.f140.m4a, .temp.mp4)
            if (mt = "" || RegExMatch(A_LoopFileName, "\.(f\d+(-\d+)?|temp)\.\w+$"))
                continue
            path := dir "\" A_LoopFileName
            h := byPath[path] ? byPath[path] : byName[A_LoopFileName]
            title := (IsObject(h) && !RegExMatch(h.title, "^https?://") && h.title != "") ? h.title : RegExReplace(A_LoopFileName, "\.\w+$")
            id := RegExMatch(h.id, "^[\w-]{11}$") ? h.id : "", mark := Pos[path]
            dur := h.dur ? h.dur : mark.d
            j .= (j = "" ? "" : ",") "{" JS("path", path) "," JS("title", title) "," JS("type", InStr(mt, "audio") ? "mp3" : "mp4") "," JN("size", A_LoopFileSize) "," JS("date", h.date != "" ? h.date : A_LoopFileTimeModified)
                . "," JS("id", id) "," JN("dur", dur) "," JS("channel", h.channel) "," JB("fav", id != "" && Favs[CaseKey(id)]) "," JN("pos", mark.t) "," JS("posAt", mark.at) "}"
        }
    }
    k := ""
    i := Hist.Length()
    while (i > 0) {
        h := Hist[i], i--
        k .= (k = "" ? "" : ",") "{" JS("key", ItemKey(h.url, h.type)) "," JS("title", h.title) "," JS("path", h.path) "," JS("id", RegExMatch(h.id, "^[\w-]{11}$") ? h.id : "") "," JS("url", h.url) "," JS("type", h.type) "," JN("dur", h.dur) "," JS("channel", h.channel) "," JS("date", h.date) "," JB("exists", FileExist(h.path)) "}"
    }
    LibCache := {rev: Rev, at: A_TickCount, json: "{""files"":[" j "],""history"":[" k "]}"}
    return LibCache.json
}

; --- Actions -----------------------------------------------------------------------------------
Api_Action(b) {
    a := b.action, t := b.target
    targets := IsObject(t) ? t : [t]
    if (a = "stop")
        Job_Stop()
    else if (a = "queue_remove" || a = "queue_first") {
        for i, uid in targets
            for q, it in Queue
                if (it.uid = uid) {
                    Queue.RemoveAt(q)
                    if (a = "queue_first")
                        Queue.InsertAt(1, it)
                    break
                }
        Queue_Save()
    } else if (a = "queue_clear")
        Queue := [], Queue_Save()
    else if (a = "retry_error") {
        todo := []
        for i, e in Errs
            for n, key in targets
                if (key = "*" || ItemKey(e.url, e.type) = key)
                    todo.Push(e)
        for i, e in todo
            Queue_Add(e.url, e.type, e.title, e.quality)
    } else if (a = "delete_error") {
        for i, key in targets
            Errs_Remove(key)
        Errs_Save()
    } else if (a = "auth_retry")
        AuthNeeded := false, HoldUntil := 0
    else if (a = "youtube_auth")
        Auth_Start()
    else if (a = "youtube_logout")
        FileDelete, %DataDir%\db\cookies.txt
    else if (a = "update")
        Upd_Start("all")
    else if (a = "install_app")
        UpdStatus.install := 1
    else if (a = "favorite" || a = "unfavorite") {
        for i, id in targets
            Favs_Set(id, a = "favorite")
    } else if (a = "ignore_clipboard")
        IgnoreClipUntil := A_TickCount + 1500
    else if (a = "open_file" && Media_Allowed(t))
        Run, "%t%",, UseErrorLevel
    else if (a = "open_folder") {
        if (Media_Allowed(t))
            Run, explorer.exe /select`,"%t%",, UseErrorLevel
        else
            Run, % "explorer.exe """ OutDir(t) """",, UseErrorLevel
    } else if (a = "delete_file") {
        ; Corbeille plutôt que suppression définitive
        fail := 0
        for i, path in targets
            if (Media_Allowed(path)) {
                FileRecycle, %path%
                if (FileExist(path))
                    fail++
                else
                    Pos.Delete(path)
            }
        Pos_Save()
        Bump()
        return "{" JB("ok", !fail) "," JN("failed", fail) "}"
    } else if (a = "history_remove") {
        i := Hist.Length()
        while (i > 0) {
            for n, key in targets
                if (key = "*" || ItemKey(Hist[i].url, Hist[i].type) = key) {
                    Hist.RemoveAt(i)
                    break
                }
            i--
        }
        Hist_Save()
    } else
        return "{""ok"":false}"
    Bump()
    SetTimer, Engine_Tick, 200
    return "{""ok"":true}"
}
