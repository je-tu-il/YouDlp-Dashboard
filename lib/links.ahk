; ------------------------------------------------------------------------------
; LIENS : détection, dédoublonnage, titres et playlists
; ------------------------------------------------------------------------------
global TitleCache := {}

VideoId(url) {
    if (RegExMatch(url, "i)^https?://(?:[\w-]+\.)?(?:youtube(?:-nocookie)?\.com/(?:watch/?\?(?:[^#\s]*&)?v=|shorts/|live/|embed/|v/)|youtu\.be/)([\w-]{11})(?![\w-])", m))
        return m1
    return ""
}

; Identifiant de playlist téléchargeable ("" pour les mix automatiques et les listes privées)
PlaylistId(url) {
    if (RegExMatch(url, "i)^https?://(?:[\w-]+\.)?(?:youtube\.com|youtu\.be)/[^\s#]*[?&]list=([\w-]+)", m))
        if (!RegExMatch(m1, "^(RD|WL$|LL$|LM$|UL)"))
            return m1
    return ""
}

; Extrait les liens d'un texte. Renvoie {videos:[{id,url}], playlists:[{list,url,video}], others:[{url}], dups:n}
; Un lien vidéo ouvert depuis une playlist compte comme vidéo ET signale sa playlist.
Links_Extract(text, allowOther := false) {
    res := {videos: [], playlists: [], others: [], dups: 0}
    text := SubStr(text, 1, 300000), seen := {}, p := 1
    while (p := RegExMatch(text, "i)https?://[^\s<>""'``|\\^{}]+", m, p)) {
        p += StrLen(m)
        url := RegExReplace(m, "[.,;:!?)\]]+$")
        ; Deux liens collés sans séparateur
        if (cut := InStr(url, "http", false, 9)) {
            if (RegExMatch(SubStr(url, cut), "i)^https?://") && !InStr(SubStr(url, 1, cut), "=http")) {
                p -= StrLen(m) - cut + 1
                url := SubStr(url, 1, cut - 1)
            }
        }
        id := VideoId(url), list := PlaylistId(url)
        if (id != "") {
            k := "v" . CaseKey(id)
            if (seen[k])
                res.dups++
            else
                seen[k] := true, res.videos.Push({id: id, url: "https://www.youtube.com/watch?v=" id})
        }
        if (list != "") {
            k := "p" . CaseKey(list)
            if (!seen[k])
                seen[k] := true, res.playlists.Push({list: list, url: "https://www.youtube.com/playlist?list=" list, video: id})
            else if (id = "")
                res.dups++
        }
        if (id = "" && list = "" && allowOther && !RegExMatch(url, "i)^https?://(?:[\w-]+\.)?(?:youtube\.com|youtu\.be)(/|$)")) {
            if (seen["o" . url])
                res.dups++
            else
                seen["o" . url] := true, res.others.Push({url: url})
        }
    }
    return res
}

; État connu d'une vidéo : "have" (fichier présent), "queued", "busy" ou ""
Item_Known(url, type) {
    k := ItemKey(url, type)
    if (Job.active && Job.item.key = k)
        return "busy"
    for i, it in Queue
        if (it.key = k)
            return "queued"
    if (HistIndex.HasKey(k) && FileExist(HistIndex[k].path))
        return "have"
    return ""
}

; Titre d'une vidéo : cb(..., titre, chaîne)
Title_Get(id, cb) {
    k := CaseKey(id)
    if (TitleCache.HasKey(k))
        return cb.Call(TitleCache[k].title, TitleCache[k].author)
    Fetch("https://www.youtube.com/oembed?format=json&url=https://www.youtube.com/watch?v=" id, Func("Title_Done").Bind(k, cb))
}

Title_Done(k, cb, ok, txt) {
    title := "", author := ""
    if (ok && IsObject(o := Json_Parse(txt)))
        title := o.title, author := o.author_name
    if (title != "")
        TitleCache[k] := {title: title, author: author}
    cb.Call(title, author)
}

; Contenu d'une playlist : cb(..., objet{title,entries} ou "", message d'erreur)
global ListJobs := {}

Playlist_Get(list, cb) {
    k := CaseKey(list)
    if (IsObject(ListJobs[k])) {
        j := ListJobs[k]
        if (j.done && A_TickCount - j.at < 600000 && IsObject(j.res))
            return cb.Call(j.res, "")
        if (!j.done) {
            j.cbs.Push(cb)
            return
        }
    }
    if (!FileExist(Tool("yt-dlp"))) {
        cb.Call("", "Le moteur de téléchargement est en cours d'installation, réessaie dans un instant.")
        return
    }
    base := DataDir "\run\list_" RegExReplace(list, "[^\w-]") "_" A_TickCount
    WriteFile(base ".urls", "https://www.youtube.com/playlist?list=" list "`n")
    conf := Yt_CommonConf()
    conf .= "--flat-playlist`n--ignore-errors`n--print " Q("%(.{id,title,duration,uploader,playlist_title})j") "`n--batch-file " Q(base ".urls") "`n"
    proc := Yt_Run(base, conf)
    ListJobs[k] := {done: false, cbs: [cb], run: base, proc: proc, until: A_TickCount + 120000}
    SetTimer, Playlist_Timer, 200
}

Playlist_Timer() {
    waiting := false
    for k, j in ListJobs {
        if (j.done)
            continue
        if (Proc_Running(j.proc) && A_TickCount < j.until) {
            waiting := true
            continue
        }
        if (Proc_Running(j.proc))
            Proc_Kill(j.proc)
        Proc_Free(j.proc)
        out := ReadFile(j.run ".out"), err := ReadFile(j.run ".err")
        res := {title: "Playlist", entries: []}, seen := {}
        Loop, Parse, out, `n, `r
        {
            if (SubStr(A_LoopField, 1, 1) != "{")
                continue
            o := Json_Parse(A_LoopField)
            if (!IsObject(o) || !RegExMatch(o.id, "^[\w-]{11}$") || seen[CaseKey(o.id)])
                continue
            seen[CaseKey(o.id)] := true
            if (o.playlist_title != "")
                res.title := o.playlist_title
            ; Vidéos supprimées ou privées : YouTube ne donne ni titre ni durée
            gone := (o.title = "" || o.title = "[Private video]" || o.title = "[Deleted video]")
            res.entries.Push({id: o.id, title: o.title, dur: Num(o.duration), channel: o.uploader, gone: gone})
            if (!gone && !TitleCache.HasKey(CaseKey(o.id)))
                TitleCache[CaseKey(o.id)] := {title: o.title, author: o.uploader}
        }
        j.done := true, j.at := A_TickCount, msg := ""
        if (res.entries.Length() = 0)
            res := "", msg := Err_Explain(err).text
        j.res := res
        Run_Clean(j.run)
        cbs := j.cbs, j.cbs := []
        for i, cb in cbs
            cb.Call(res, msg)
    }
    if (!waiting)
        SetTimer, Playlist_Timer, Off
}
