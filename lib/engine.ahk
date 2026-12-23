; ------------------------------------------------------------------------------
; MOTEUR : exécution de yt-dlp, file d'attente, reprise, erreurs, mises à jour
; ------------------------------------------------------------------------------
global Job := {active: false}
global HoldUntil := 0            ; pause automatique (réseau coupé)
global HoldReason := ""
global AuthNeeded := false       ; YouTube réclame une connexion : la file attend au lieu d'insister
global AuthAt := 0
global AuthProc := ""
global UpdProc := ""             ; script de mise à jour en cours
global UpdStatus := {}
global UpdAgain := ""

Tool(name) {
    ; yt-dlp : version dépaquetée installée par update.ps1 (démarrage bien plus rapide que l'exe unique)
    if (name = "yt-dlp") {
        dir := Trim(ReadFile(BinDir "\yt-dlp.txt"), " `r`n`t")
        if (dir != "" && FileExist(BinDir "\" dir "\yt-dlp.exe"))
            return BinDir "\" dir "\yt-dlp.exe"
    }
    if (FileExist(BinDir "\" name ".exe"))
        return BinDir "\" name ".exe"
    VarSetCapacity(p, 1040, 0)
    if (DllCall("SearchPath", "Ptr", 0, "Str", name ".exe", "Ptr", 0, "UInt", 520, "Str", p, "Ptr", 0))
        return p
    return ""
}

; Argument entre guillemets pour un fichier de configuration yt-dlp
Q(s) {
    s := StrReplace(s, "\", "\\")
    return """" StrReplace(s, """", "\""") """"
}

Yt_CommonConf() {
    c := "--encoding utf-8`n--no-warnings`n--socket-timeout 20`n"
    if (d := Tool("deno"))
        c .= "--js-runtimes " Q("deno:" d) "`n"
    else if (d := Tool("node"))
        c .= "--js-runtimes " Q("node:" d) "`n"
    ck := DataDir "\db\cookies.txt"
    if (FileExist(ck))
        c .= "--cookies " Q(ck) "`n"
    return c
}

; Toutes les options passent par un fichier : aucun lien ni titre n'atteint l'interpréteur de commandes
Yt_Run(base, conf) {
    WriteFile(base ".conf", "# coding: utf-8`n" conf)
    exe := Tool("yt-dlp")
    cmd := ComSpec " /d /c """"" exe """ --ignore-config --config-locations """ base ".conf"" > """ base ".out"" 2> """ base ".err"""""
    return Proc_Start(cmd)
}

Run_Clean(base) {
    for i, ext in ["conf", "urls", "out", "err", "json"]
        FileDelete, %base%.%ext%
}

Proc_Start(cmd) {
    pid := 0
    Run, %cmd%, %DataDir%, Hide UseErrorLevel, pid
    if (!pid)
        return ""
    h := DllCall("OpenProcess", "UInt", 0x100000 | 0x1000, "Int", 0, "UInt", pid, "Ptr")
    return {pid: pid, h: h}
}

Proc_Running(p) {
    return IsObject(p) && p.h && DllCall("WaitForSingleObject", "Ptr", p.h, "UInt", 0) = 258
}

Proc_Exit(p) {
    code := -1
    if (IsObject(p) && p.h)
        DllCall("GetExitCodeProcess", "Ptr", p.h, "Int*", code)
    return code
}

Proc_Free(p) {
    if (IsObject(p) && p.h)
        DllCall("CloseHandle", "Ptr", p.h), p.h := 0
}

; Arrête uniquement ce processus et ses enfants (jamais les autres yt-dlp de la machine)
Proc_Kill(p) {
    if (!Proc_Running(p))
        return
    pid := p.pid
    RunWait, taskkill.exe /PID %pid% /T /F,, Hide UseErrorLevel
}

; --- Ajout ------------------------------------------------------------------------------------
; Renvoie "added", "queued", "busy" (déjà en file / en cours) ou "have" (déjà téléchargé)
Queue_Add(url, type, title := "", quality := "", sb := "", force := false, save := true) {
    if (!RegExMatch(url, "i)^https?://[^\s|""]+$"))
        return "bad"
    known := Item_Known(url, type)
    if (known = "busy" || known = "queued" || (known = "have" && !force))
        return known
    it := Item_New(url, type, title, quality, sb)
    it.force := force
    Queue.Push(it)
    Errs_Remove(it.key)
    if (save)
        Queue_Save(), Errs_Save()
    if (it.id != "" && it.title = "")
        Title_Get(it.id, Func("Queue_Titled").Bind(it))
    SetTimer, Engine_Tick, 400
    return "added"
}

Queue_Titled(it, title, author) {
    if (title != "")
        it.title := title, Queue_Save()
}

; Ajoute une liste de vidéos dans un format. Renvoie {added, skipped}
Queue_AddMany(videos, type) {
    r := {added: 0, skipped: 0}
    for i, v in videos {
        if (v.gone)
            continue
        st := Queue_Add(v.url != "" ? v.url : "https://www.youtube.com/watch?v=" v.id, type, v.title, "", "", false, false)
        if (st = "added")
            r.added++
        else
            r.skipped++
    }
    Queue_Save(), Errs_Save()
    return r
}

; --- Boucle principale ------------------------------------------------------------------------
Engine_Tick() {
    static busy := false
    if (busy)
        return
    busy := true
    if (Job.active) {
        if (Proc_Running(Job.proc))
            Job_Progress()
        else
            Job_Finish()
    }
    Upd_Watch()
    Auth_Watch()
    Sync_Read()
    if (!Job.active && Queue.Length() && Engine_Ready())
        Job_Start()
    SetTimer, Engine_Tick, % Job.active ? 500 : 1500
    busy := false
}

Engine_Ready() {
    if (HoldUntil && A_TickCount < HoldUntil)
        return false
    if (HoldUntil)
        HoldUntil := 0, HoldReason := "", Bump()
    if (AuthNeeded) {
        ; Nouvel essai discret toutes les 30 min, le blocage étant souvent temporaire
        if (A_TickCount - AuthAt < 1800000 && Queue[1].id != "")
            return false
    }
    if (Proc_Running(UpdProc) && UpdStatus.phase != "optional" && UpdStatus.phase != "app")
        return false
    if (Tool("yt-dlp") = "" || Tool("ffmpeg") = "" || (Queue[1].id != "" && Tool("deno") = "" && Tool("node") = "")) {
        if (!Proc_Running(UpdProc) && A_TickCount - Num(UpdStatus.endedAt) > 60000)
            Upd_Start("engine")
        return false
    }
    return true
}

Job_Start() {
    it := Queue.RemoveAt(1)
    Queue_Save()
    ; Dernier filet : si le fichier est apparu entre-temps, on n'appelle pas yt-dlp
    if (!it.force && Item_Known(it.url, it.type) = "have") {
        Bump()
        return
    }
    WriteFile(DataDir "\db\current.txt", Item_Line(it))
    dir := OutDir(it.type), base := DataDir "\run\job_" A_TickCount
    WriteFile(base ".urls", it.url "`n")

    ; Deux vidéos différentes au titre identique : l'identifiant évite l'écrasement
    name := "%(title).180B.%(ext)s"
    for i, h in Hist
        if (h.title = it.title && ItemKey(h.url, h.type) != it.key && h.type = it.type) {
            name := "%(title).160B [%(id)s].%(ext)s"
            break
        }

    c := Yt_CommonConf()
    if (it.type = "mp3") {
        lang := Cfg.audioLang = "original" ? "" : "ba[language^=" Cfg.audioLang "]/"
        q := RegExMatch(it.quality, "^\d+k$") ? it.quality : Cfg.audioQuality
        c .= "-f " Q(lang "ba/b") "`n-x`n--audio-format mp3`n--audio-quality " q "`n--postprocessor-args " Q("ffmpeg:-avoid_negative_ts make_zero") "`n"
    } else
        c .= "-f " Q(VideoFormat(it.quality)) "`n--merge-output-format mp4`n"
    c .= "--ffmpeg-location " Q(PathDir(Tool("ffmpeg"))) "`n"
    ; La découpe des sponsors exige ffprobe
    if (it.sb && it.id != "" && !it.noSb && FileExist(PathDir(Tool("ffmpeg")) "\ffprobe.exe"))
        c .= "--sponsorblock-remove sponsor,intro,outro,selfpromo,preview`n"
    if (it.fresh)
        c .= "--no-continue`n"
    if (it.force)
        c .= "--force-overwrites`n"
    c .= "-P " Q("home:" dir) "`n-o " Q(name) "`n--no-playlist`n--retries 10`n--fragment-retries 10`n--newline`n--progress`n--progress-delta 0.4`n"
    c .= "--progress-template " Q("download:PROG|%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s|%(progress._total_bytes_str)s|%(progress._total_bytes_estimate_str)s|%(info.vcodec)s|%(info.acodec)s") "`n"
    c .= "--progress-template " Q("postprocess:POST|%(progress.postprocessor)s") "`n"
    c .= "--print-to-file " Q("after_move:%(.{id,title,duration,uploader,filepath})j") " " Q(StrReplace(base ".json", "%", "%%")) "`n"
    c .= "--batch-file " Q(base ".urls") "`n"

    Job := {active: true, item: it, run: base, percent: 0, speed: "", eta: "", size: "", stage: "Préparation", started: A_TickCount}
    Job.proc := Yt_Run(base, c)
    WriteFile(DataDir "\run\job.pid", Job.proc.pid "|" Proc_Born(Job.proc.pid))
    Bump()
}

VideoFormat(q) {
    lang := Cfg.audioLang = "original" ? "" : Cfg.audioLang
    h := (q = "best") ? "" : "[height<=" (RegExMatch(q, "^\d{3,4}$") ? q : 1080) "]"
    ; Jusqu'en 1080p on préfère le MP4 natif ; au-delà il n'existe souvent qu'en VP9/AV1
    exts := (q = "best" || q > 1080) ? [["", ""]] : [["[ext=mp4]", "[ext=m4a]"], ["", ""]]
    out := ""
    for i, e in exts {
        if (lang != "")
            out .= "bv*" h e[1] "+ba[language^=" lang "]" e[2] "/"
        out .= "bv*" h e[1] "+ba" e[2] "/"
    }
    return out "b" h "/b"
}

PathDir(p) {
    SplitPath, p,, d
    return d
}

Job_Progress() {
    f := FileOpen(Job.run ".out", "r", "UTF-8")
    if (!IsObject(f))
        return
    if (f.Length > 3000)
        f.Seek(-3000, 2)
    tail := f.Read()
    f.Close()
    last := ""
    Loop, Parse, tail, `n, `r
        if (RegExMatch(A_LoopField, "^(PROG|POST)\|"))
            last := A_LoopField
    if (last = "")
        return
    p := StrSplit(last, "|", " ")
    if (p[1] = "POST") {
        Job.stage := InStr(p[2], "Merger") ? "Assemblage" : (InStr(p[2], "Extract") ? "Conversion MP3" : "Finalisation")
        Job.percent := 97, Job.speed := "", Job.eta := ""
        return
    }
    pc := Num(RegExReplace(p[2], "[^\d.]"))
    hasV := (p[7] != "none" && p[7] != "NA"), hasA := (p[8] != "none" && p[8] != "NA")
    ; Vidéo et audio arrivent en deux fichiers : on les ramène à une seule barre
    if (Job.item.type = "mp3")
        Job.stage := "Audio", Job.percent := pc * 0.95
    else if (hasV && !hasA)
        Job.stage := "Vidéo", Job.percent := pc * 0.85
    else if (hasA && !hasV)
        Job.stage := "Audio", Job.percent := 85 + pc * 0.1
    else
        Job.stage := "Vidéo", Job.percent := pc * 0.95
    Job.speed := RegExMatch(p[3], "\d") ? FrUnit(p[3]) : "", Job.eta := RegExMatch(p[4], "\d") ? p[4] : ""
    Job.size := FrUnit(RegExMatch(p[5], "\d") ? p[5] : (RegExMatch(p[6], "\d") ? p[6] : ""))
}

FrUnit(s) {
    s := RegExReplace(s, "([\d.]+)\s*([KMGT])iB", "$1 $2o")
    return StrReplace(StrReplace(s, "Ko", "ko"), ".", ",")
}

Job_Finish() {
    it := Job.item, base := Job.run
    code := Proc_Exit(Job.proc)
    Proc_Free(Job.proc)
    err := ReadFile(base ".err"), res := Json_Parse(ReadFile(base ".json"))
    stopped := Job.stopped
    Job := {active: false}
    FileDelete, %DataDir%\db\current.txt
    FileDelete, %DataDir%\run\job.pid

    if (!stopped && IsObject(res) && res.filepath != "" && FileExist(res.filepath)) {
        if (AuthNeeded && it.id != "")
            AuthNeeded := false
        title := res.title != "" ? res.title : it.title
        Hist_Add({title: title, path: res.filepath, id: it.id != "" ? it.id : res.id, type: it.type, dur: Num(res.duration), channel: res.uploader, date: A_Now, url: it.url})
        Notify("Téléchargement terminé", title)
    } else if (!stopped)
        Job_Failed(it, Err_Explain(err), err)
    Run_Clean(base)
    Bump()
}

Job_Failed(it, e, raw) {
    WriteFile(DataDir "\db\last_error.txt", raw)
    if (e.kind = "range" && !it.fresh) {
        it.fresh := true, Requeue(it)
        return
    }
    if (e.kind = "sponsor" && !it.noSb) {
        it.noSb := true, Requeue(it)
        return
    }
    if (e.kind = "net" && it.retry < 20) {
        it.retry++
        HoldUntil := A_TickCount + (it.retry < 4 ? 20000 : 120000), HoldReason := "Connexion internet perdue, reprise automatique"
        Requeue(it)
        return
    }
    if (e.kind = "auth") {
        first := !AuthNeeded
        AuthNeeded := true, AuthAt := A_TickCount
        Requeue(it)
        if (first)
            Popup_Auth()
        return
    }
    if (e.kind = "engine" && it.retry < 1) {
        ; YouTube a changé quelque chose : on met yt-dlp à jour puis on réessaie une fois
        it.retry++
        Requeue(it)
        Upd_Start("ytdlp")
        return
    }
    Errs_Remove(it.key)
    Errs.Push({url: it.url, type: it.type, reason: e.text, title: it.title, quality: it.quality, kind: e.kind})
    Errs_Save()
    Notify("Téléchargement impossible", (it.title != "" ? it.title : it.url) "`n" e.text, 3)
}

Requeue(it) {
    Queue.InsertAt(1, it)
    Queue_Save()
}

; Traduit la sortie de yt-dlp en cause compréhensible. kind : auth, net, range, gone, disk, sponsor, engine
Err_Explain(txt) {
    line := ""
    Loop, Parse, txt, `n, `r
        if (InStr(A_LoopField, "ERROR:") = 1)
            line := A_LoopField
    if (line = "")
        line := Trim(txt, " `r`n`t")
    static rules := [["Sign in to confirm you|HTTP Error 429|confirm you.re not a bot", "auth", "YouTube demande de se connecter pour continuer."]
        , ["Sign in to confirm your age|age-restricted", "age", "Vidéo soumise à une limite d'âge : connecte-toi à YouTube dans les réglages."]
        , ["Private video", "gone", "Vidéo privée."]
        , ["members-only|Join this channel", "gone", "Vidéo réservée aux membres de la chaîne."]
        , ["Premieres in|live event will begin", "gone", "La vidéo n'est pas encore diffusée."]
        , ["not available in your country|blocked it in your country", "gone", "Vidéo bloquée dans ton pays."]
        , ["playlist does not exist", "gone", "Cette playlist n'existe pas ou est privée."]
        , ["Video unavailable|has been removed|account associated with this video|This video is not available", "gone", "Vidéo supprimée ou indisponible."]
        , ["HTTP Error 416", "range", "Fichier partiel inutilisable."]
        , ["SponsorBlock", "sponsor", "Le service SponsorBlock ne répond pas."]
        , ["No space left|Errno 28", "disk", "Plus de place sur le disque."]
        , ["Permission denied|Access is denied|Errno 13", "disk", "Écriture refusée dans le dossier de destination."]
        , ["getaddrinfo failed|Failed to resolve|timed out|Unable to connect|Connection refused|Connection reset|Network is unreachable|WinError 100\d\d", "net", "Connexion internet indisponible."]
        , ["Unsupported URL", "gone", "Ce site n'est pas pris en charge."]
        , ["Requested format is not available", "engine", "Aucun format compatible trouvé."]
        , ["HTTP Error 403", "engine", "YouTube a refusé le téléchargement (403)."]]
    for i, r in rules
        if (RegExMatch(line, "i)" r[1]))
            return {kind: r[2], text: r[3]}
    line := RegExReplace(line, "^ERROR:\s*(\[[^\]]+\]\s*)?([\w-]{11}:\s*)?")
    return {kind: "engine", text: line = "" ? "Le téléchargement s'est arrêté sans explication." : SubStr(line, 1, 260)}
}

Job_Stop() {
    if (!Job.active)
        return
    Job.stopped := true
    Proc_Kill(Job.proc)
    Job_Finish()
}

; --- Fichier partagé (Syncthing, notes du téléphone) -------------------------------------------
Sync_Read() {
    src := Cfg.syncFile
    if (src = "" || !FileExist(src))
        return
    tmp := DataDir "\run\sync.txt"
    FileMove, %src%, %tmp%, 1
    if (ErrorLevel)
        return
    txt := ReadFile(tmp)
    ; Un lien par ligne, avec "mp3=" ou "mp4=" devant si besoin
    Loop, Parse, txt, `n, `r
    {
        type := RegExMatch(A_LoopField, "i)^\s*mp3\s*=") ? "mp3" : "mp4"
        found := Links_Extract(A_LoopField, true)
        Queue_AddMany(found.videos, type)
        Queue_AddMany(found.others, type)
        for i, p in found.playlists
            if (p.video = "")
                Playlist_Get(p.list, Func("Playlist_AddAll").Bind(type, false))
    }
    FileDelete, %tmp%
}

Playlist_AddAll(type, toast, res, msg) {
    if (!IsObject(res)) {
        if (toast)
            Popup_Toast("Playlist illisible", msg)
        return
    }
    r := Queue_AddMany(res.entries, type)
    if (toast)
        Popup_Toast(Added_Text(r), res.title)
}

Added_Text(r) {
    t := r.added = 0 ? "Rien à ajouter" : (r.added = 1 ? "1 téléchargement ajouté" : r.added " téléchargements ajoutés")
    if (r.skipped)
        t .= r.skipped = 1 ? " · 1 déjà là" : " · " r.skipped " déjà là"
    return t
}

; --- Mises à jour -----------------------------------------------------------------------------
; mode : all (quotidien), engine (outils manquants), ytdlp (après un échec), app (installer la nouvelle version)
Upd_Start(mode) {
    if (Proc_Running(UpdProc)) {
        UpdAgain := mode
        return
    }
    ps := ScriptsDir "\update.ps1"
    if (!FileExist(ps))
        return
    st := DataDir "\run\update.txt"
    FileDelete, %st%
    dev := IsDev ? " -Dev" : ""
    cmd := "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File """ ps """ -Mode " mode " -BinDir """ BinDir """ -DataDir """ DataDir """ -Version " APP_VERSION " -Edition " EDITION dev
    UpdStatus := {phase: "start", mode: mode, text: "Vérification des mises à jour", latest: UpdStatus.latest, ready: UpdStatus.ready}
    UpdProc := Proc_Start(cmd)
    if (!IsObject(UpdProc))
        UpdStatus.phase := "error", UpdStatus.text := "PowerShell est introuvable", UpdStatus.endedAt := A_TickCount
    Bump()
}

Upd_Watch() {
    static lastRaw := ""
    if (IsObject(UpdProc)) {
        raw := ReadFile(DataDir "\run\update.txt")
        if (raw != lastRaw) {
            lastRaw := raw
            Loop, Parse, raw, `n, `r
                if (RegExMatch(A_LoopField, "^(\w+)=(.*)$", m))
                    UpdStatus[m1] := m2
            Bump()
        }
        if (!Proc_Running(UpdProc)) {
            Proc_Free(UpdProc)
            UpdProc := "", UpdStatus.endedAt := A_TickCount
            if (UpdStatus.phase != "done" && UpdStatus.phase != "error")
                UpdStatus.phase := "error", UpdStatus.text := "La mise à jour a été interrompue"
            if (UpdStatus.mode = "all" && UpdStatus.phase = "done")
                Cfg_Set("lastUpdate", A_Now)
            EngineVersion := ""
            Bump()
            if (UpdAgain != "") {
                next := UpdAgain, UpdAgain := ""
                Upd_Start(next)
            }
        }
    }
    ; Installe la nouvelle version de l'application quand rien n'est en cours et que personne ne regarde
    if (UpdStatus.ready != "" && !Job.active && !IsObject(UpdProc) && (UpdStatus.install || (Cfg.autoUpdate && A_TickCount - LastMediaAt > 600000 && A_TickCount - LastSeenAt > 60000)))
        App_Swap()
}

; Vérification quotidienne, robuste à la mise en veille
Upd_Daily() {
    if (!Cfg.autoUpdate)
        return
    last := Cfg.lastUpdate, hours := A_Now
    if (last != "") {
        EnvSub, hours, %last%, Hours
        if (hours < 20 && hours >= 0)
            return
    }
    Upd_Start("all")
}

App_Swap() {
    new := UpdStatus.ready, UpdStatus.ready := "", UpdStatus.install := ""
    if (!A_IsCompiled || !FileExist(new))
        return
    me := A_ScriptFullPath, old := me ".old"
    FileDelete, %old%
    FileMove, %me%, %old%, 1
    if (ErrorLevel) {
        UpdStatus.phase := "error", UpdStatus.text := "Mise à jour prête mais le dossier de l'application est protégé en écriture"
        Bump()
        return
    }
    FileMove, %new%, %me%, 1
    if (ErrorLevel) {
        FileMove, %old%, %me%, 1
        return
    }
    App_Release()
    Run, "%me%" --updated, %A_ScriptDir%, UseErrorLevel
    if (ErrorLevel) {
        FileMove, %me%, %new%, 1
        FileMove, %old%, %me%, 1
        Run, "%me%", %A_ScriptDir%, UseErrorLevel
    }
    ExitApp
}

; --- Connexion YouTube ------------------------------------------------------------------------
Auth_Start() {
    if (Proc_Running(AuthProc))
        return
    ps := ScriptsDir "\yt_login.ps1"
    AuthProc := Proc_Start("powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File """ ps """ -DataDir """ DataDir """")
    Bump()
}

Auth_Watch() {
    if (!IsObject(AuthProc) || Proc_Running(AuthProc))
        return
    ok := Proc_Exit(AuthProc) = 0
    Proc_Free(AuthProc)
    AuthProc := ""
    if (ok) {
        AuthNeeded := false
        ; Relance tout ce qui avait échoué faute de connexion
        retry := []
        for i, e in Errs
            if (e.kind = "auth" || e.kind = "age")
                retry.Push(e)
        for i, e in retry
            Queue_Add(e.url, e.type, e.title, e.quality)
        Popup_Toast("Connecté à YouTube", "Les téléchargements reprennent.")
    } else
        Popup_Toast("Connexion non terminée", "Aucun compte YouTube détecté dans la fenêtre.")
    Bump()
}
