; ------------------------------------------------------------------------------
; DONNEES : réglages, file d'attente, historique, erreurs, positions de lecture
; Tout est gardé en mémoire et réécrit de façon atomique (.tmp puis remplacement).
; ------------------------------------------------------------------------------
global Cfg := {}
global Queue := []
global Hist := []
global HistIndex := {}
global Errs := []
global Favs := {}
global Pos := {}
global Rev := 1
global PathWarning := ""

; section, clé ini, valeur par défaut
global CfgMap := { "theme": ["General", "Theme", "system"]
    , "accent": ["UI", "Accent", "coral"]
    , "syncFile": ["General", "SyncthingFile", ""]
    , "sponsorBlock": ["General", "SponsorBlock", 1]
    , "clipboardMonitor": ["General", "ClipboardMonitor", 1]
    , "notifications": ["General", "Notifications", 1]
    , "autoUpdate": ["General", "AutoUpdate", 1]
    , "lastUpdate": ["General", "LastUpdateStamp", ""]
    , "pathMP4": ["Paths", "MP4", ""]
    , "pathMP3": ["Paths", "MP3", ""]
    , "quality": ["Quality", "VideoQuality", "1080"]
    , "audioQuality": ["Quality", "AudioQuality", "192k"]
    , "audioLang": ["Quality", "AudioLang", "fr"]
    , "autoClosePopup": ["UI", "AutoClosePopup", 12]
    , "popupKeys": ["UI", "PopupKeys", 1] }

Bump() {
    Rev++
}

WriteFile(path, text) {
    tmp := path . ".tmp"
    f := FileOpen(tmp, "w", "UTF-8-RAW")
    if (!IsObject(f))
        return false
    f.Write(text)
    f.Close()
    return DllCall("MoveFileEx", "Str", tmp, "Str", path, "UInt", 1 | 8)
}

ReadFile(path) {
    if (!FileExist(path))
        return ""
    FileRead, txt, *P65001 %path%
    return txt
}

; Nettoie un champ destiné aux fichiers à séparateur
Field(s) {
    s := StrReplace(s, "|", "-")
    s := StrReplace(s, "`r", "")
    s := StrReplace(s, "`n", " ")
    return Trim(s, " `t" . Chr(0xFEFF))
}

DefaultFolder(csidl, fallback) {
    VarSetCapacity(p, 1040, 0)
    if (DllCall("shell32\SHGetFolderPath", "Ptr", 0, "Int", csidl, "Ptr", 0, "UInt", 0, "Str", p) = 0 && p != "")
        return p . "\YouDlp"
    return DataDir . "\Downloads\" . fallback
}

Cfg_Load() {
    ini := DataDir "\db\settings.ini"
    for key, m in CfgMap {
        sec := m[1], name := m[2], def := m[3]
        IniRead, v, %ini%, %sec%, %name%, % " "
        v := Trim(v)
        Cfg[key] := (v = "" || v = "ERROR") ? def : v
    }
    ; Anciens noms de thèmes
    if (Cfg.theme = "apple")
        Cfg.theme := "mist"
    if (Cfg.pathMP4 = "")
        Cfg.pathMP4 := DefaultFolder(0x0E, "MP4")
    if (Cfg.pathMP3 = "")
        Cfg.pathMP3 := DefaultFolder(0x0D, "MP3")
    Cfg_CheckFolders()
}

Cfg_Set(key, val) {
    if (!CfgMap.HasKey(key))
        return
    Cfg[key] := val
    ini := DataDir "\db\settings.ini", sec := CfgMap[key][1], name := CfgMap[key][2]
    IniWrite, %val%, %ini%, %sec%, %name%
}

; Dossier réellement utilisable : si le disque configuré est absent, on se replie sans perdre le réglage
OutDir(type) {
    want := (type = "mp3") ? Cfg.pathMP3 : Cfg.pathMP4
    if (!InStr(FileExist(want), "D"))
        FileCreateDir, %want%
    if (InStr(FileExist(want), "D"))
        return want
    alt := (type = "mp3") ? DefaultFolder(0x0D, "MP3") : DefaultFolder(0x0E, "MP4")
    FileCreateDir, %alt%
    return alt
}

Cfg_CheckFolders() {
    PathWarning := ""
    for i, t in ["mp4", "mp3"] {
        want := (t = "mp3") ? Cfg.pathMP3 : Cfg.pathMP4
        got := OutDir(t)
        if (got != want)
            PathWarning := "Dossier inaccessible : " want ". Les fichiers vont dans " got " en attendant."
    }
}

; --- File d'attente : url|type|titre|qualité|sponsorblock|essais|dernière erreur traitée -------
Queue_Load() {
    Queue := []
    ; Un téléchargement interrompu (arrêt du PC, plantage) repart en tête : yt-dlp reprend le fichier partiel
    txt := ReadFile(DataDir "\db\current.txt") . "`n" . ReadFile(DataDir "\db\queue.txt")
    seen := {}
    Loop, Parse, txt, `n, `r
    {
        p := StrSplit(Trim(A_LoopField, " `t" . Chr(0xFEFF)), "|")
        if (p.Length() < 2 || !RegExMatch(p[1], "i)^https?://\S+$"))
            continue
        it := Item_New(p[1], p[2], p[3], p[4], p[5])
        it.retry := p[6] ? p[6] + 0 : 0
        if (seen[it.key])
            continue
        seen[it.key] := true
        Queue.Push(it)
    }
    FileDelete, %DataDir%\db\current.txt
}

Item_Line(it) {
    return it.url "|" it.type "|" Field(it.title) "|" it.quality "|" it.sb "|" it.retry "`n"
}

Queue_Save() {
    txt := ""
    for i, it in Queue
        txt .= Item_Line(it)
    WriteFile(DataDir "\db\queue.txt", txt)
    Bump()
}

Item_New(url, type, title := "", quality := "", sb := "") {
    type := (type = "mp3") ? "mp3" : "mp4"
    id := VideoId(url)
    if (id != "")
        url := "https://www.youtube.com/watch?v=" id
    if (quality = "" || (type = "mp3") != (InStr(quality, "k") > 0))
        quality := (type = "mp3") ? Cfg.audioQuality : Cfg.quality
    if (sb = "")
        sb := Cfg.sponsorBlock
    if (title = "" && id != "" && TitleCache[id])
        title := TitleCache[id].title
    static uid := 0
    uid++
    return {uid: uid, url: url, id: id, type: type, title: title, quality: quality, sb: sb ? 1 : 0, retry: 0, key: ItemKey(url, type)}
}

; Identité d'un téléchargement : même vidéo + même format = même élément, quelle que soit la forme du lien
ItemKey(url, type) {
    id := VideoId(url)
    return (id != "" ? "yt:" . CaseKey(id) : url) . "|" . type
}

; Les clés d'objets AHK ignorent la casse, pas les identifiants YouTube : on encode les majuscules
CaseKey(id) {
    return RegExReplace(id, "([A-Z])", "$1^")
}

; --- Historique : titre|||chemin|||id|||format|||durée|||chaîne|||date|||url ------------------
Hist_Load() {
    Hist := []
    txt := ReadFile(DataDir "\db\history.txt")
    seen := {}
    Loop, Parse, txt, `n, `r
    {
        p := StrSplit(Trim(A_LoopField, " `t" . Chr(0xFEFF)), "|||")
        if (p.Length() < 4)
            continue
        h := {title: p[1], path: p[2], id: p[3], type: (p[4] = "mp3") ? "mp3" : "mp4", dur: Num(p[5]), channel: (p[6] = "NA") ? "" : p[6], date: p[7], url: p[8]}
        if (h.url = "" && RegExMatch(h.id, "^[\w-]{11}$"))
            h.url := "https://www.youtube.com/watch?v=" h.id
        h.title := Title_Repair(h.title, h.path)
        k := ItemKey(h.url, h.type)
        if (seen.HasKey(k)) {
            Hist[seen[k]] := h
            continue
        }
        Hist.Push(h), seen[k] := Hist.Length()
    }
    Hist_Reindex()
}

; Les versions 1.x enregistraient parfois "\u0027" ou l'adresse à la place du titre
Title_Repair(title, path) {
    if (RegExMatch(title, "i)\\u[0-9a-f]{4}")) {
        at := 1
        try title := Json_String("""" StrReplace(title, """", "\""") """", at)
    }
    if (path != "" && (title = "" || RegExMatch(title, "i)^https?://"))) {
        SplitPath, path,,,, name
        title := name
    }
    return Field(title)
}

Hist_Reindex() {
    HistIndex := {}
    for i, h in Hist
        HistIndex[ItemKey(h.url, h.type)] := h
}

Hist_Save() {
    txt := ""
    for i, h in Hist
        txt .= Field(h.title) "|||" h.path "|||" h.id "|||" h.type "|||" h.dur "|||" Field(h.channel) "|||" h.date "|||" h.url "`n"
    WriteFile(DataDir "\db\history.txt", txt)
    Hist_Reindex()
    Bump()
}

Hist_Add(h) {
    h.title := Field(h.title)
    k := ItemKey(h.url, h.type)
    i := Hist.Length()
    while (i > 0) {
        if (ItemKey(Hist[i].url, Hist[i].type) = k)
            Hist.RemoveAt(i)
        i--
    }
    Hist.Push(h)
    Hist_Save()
}

Num(v) {
    if v is number
        return v + 0
    return 0
}

; --- Erreurs : id|||format|||raison|||titre|||url|||qualité|||type d'erreur -------------------
Errs_Load() {
    Errs := []
    txt := ReadFile(DataDir "\db\errors.txt")
    Loop, Parse, txt, `n, `r
    {
        p := StrSplit(Trim(A_LoopField, " `t" . Chr(0xFEFF)), "|||")
        if (p.Length() < 3)
            continue
        url := p[5] != "" ? p[5] : (RegExMatch(p[1], "^[\w-]{11}$") ? "https://www.youtube.com/watch?v=" p[1] : "")
        if (url != "")
            Errs.Push({url: url, type: p[2], reason: p[3], title: p[4], quality: p[6], kind: p[7]})
    }
}

Errs_Save() {
    txt := ""
    for i, e in Errs
        txt .= VideoId(e.url) "|||" e.type "|||" Field(e.reason) "|||" Field(e.title) "|||" e.url "|||" e.quality "|||" e.kind "`n"
    WriteFile(DataDir "\db\errors.txt", txt)
    Bump()
}

Errs_Remove(key) {
    i := Errs.Length()
    while (i > 0) {
        if (key = "*" || ItemKey(Errs[i].url, Errs[i].type) = key)
            Errs.RemoveAt(i)
        i--
    }
}

; --- Favoris ----------------------------------------------------------------------------------
Favs_Load() {
    Favs := {}
    IniRead, keys, %DataDir%\db\favorites.ini, Favorites
    Loop, Parse, keys, `n, `r
    {
        id := StrSplit(A_LoopField, "=")[1]
        if (id != "" && id != "ERROR")
            Favs[CaseKey(id)] := true
    }
}

Favs_Set(id, on) {
    if (!RegExMatch(id, "^[\w-]{1,64}$"))
        return
    if (on) {
        Favs[CaseKey(id)] := true
        IniWrite, 1, %DataDir%\db\favorites.ini, Favorites, %id%
    } else {
        Favs.Delete(CaseKey(id))
        IniDelete, %DataDir%\db\favorites.ini, Favorites, %id%
    }
    Bump()
}

; --- Positions de lecture : chemin|position|durée|date ----------------------------------------
Pos_Load() {
    Pos := {}
    txt := ReadFile(DataDir "\db\positions.txt")
    Loop, Parse, txt, `n, `r
    {
        p := StrSplit(A_LoopField, "|")
        if (p.Length() >= 4 && p[1] != "")
            Pos[p[1]] := {t: Num(p[2]), d: Num(p[3]), at: p[4], path: p[1]}
    }
}

Pos_Set(path, t, d) {
    Pos[path] := {t: Num(t), d: Num(d), at: A_Now, path: path}
    LibCache.rev := -1
    SetTimer, Pos_Save, -1500
}

Pos_Save() {
    txt := ""
    for k, p in Pos
        txt .= p.path "|" Round(p.t, 1) "|" Round(p.d, 1) "|" p.at "`n"
    WriteFile(DataDir "\db\positions.txt", txt)
}
