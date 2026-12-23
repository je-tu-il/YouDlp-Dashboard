; ------------------------------------------------------------------------------
; ENCART FLOTTANT : carte dessinée avec GDI+ (vrais arrondis, ombre douce, texte lissé)
; Toutes les mesures sont en pixels à 100 % puis multipliées par l'échelle de l'écran.
; ------------------------------------------------------------------------------
global Pop := {open: false}
global PopHwnd := 0
global GdipToken := 0
global AccentHex := {coral: "FF5A3C", blue: "3B82F6", emerald: "10A873", violet: "8B5CF6", orange: "F28A1A", pink: "E94B8A"}
global IgnoreClipUntil := 0

ClipChanged(type) {
    if (type != 1 || !Cfg.clipboardMonitor || A_TickCount < IgnoreClipUntil)
        return
    text := ""
    Loop, 4 {
        try {
            text := Clipboard
            break
        } catch e {
            Sleep, 40
        }
    }
    Clip_Handle(text)
}

Clip_Handle(text) {
    static lastText := "", lastAt := 0
    if (!InStr(text, "youtu"))
        return
    if (text == lastText && A_TickCount - lastAt < 3500)
        return
    found := Links_Extract(text)
    if (!found.videos.Length() && !found.playlists.Length())
        return
    lastText := text, lastAt := A_TickCount
    Popup_Links(found)
}

Popup_Links(found) {
    v := found.videos, pl := found.playlists
    p := {kind: "links", videos: v, playlists: pl, whole: (v.Length() = 0), titles: {}, thumbs: [], dups: found.dups}
    if (v.Length() = 1 && pl.Length() <= 1) {
        p.mode := "one", p.kicker := pl.Length() ? "Vidéo dans une playlist" : "Lien YouTube copié", p.title := v[1].url
    } else if (v.Length() = 0 && pl.Length() = 1) {
        p.mode := "list", p.kicker := "Playlist YouTube copiée", p.title := "Lecture de la playlist…"
    } else {
        p.mode := "many", p.kicker := "Plusieurs liens copiés"
        n := v.Length(), m := 0
        for i, x in pl
            if (x.video = "")
                m++
        p.title := n ? n " vidéo" (n > 1 ? "s" : "") : ""
        if (m)
            p.title .= (n ? " et " : "") m " playlist" (m > 1 ? "s" : "")
    }
    Popup_Sub(p)
    p.buttons := [{act: "mp4", label: "Vidéo", detail: "MP4 " QualityLabel(Cfg.quality), key: "←"}
        , {act: "mp3", label: "Audio", detail: "MP3 " QualityLabel(Cfg.audioQuality), key: "→"}]
    p.footer := [{act: "custom", label: (p.mode = "one" && !p.whole) ? "Choisir la qualité" : "Personnaliser", key: "↓"}]
    p.seconds := Cfg.autoClosePopup
    Popup_Open(p)
    for i, x in v {
        if (i > 3)
            break
        Popup_LoadThumb(p, i, x.id)
    }
    if (p.mode = "one")
        Title_Get(v[1].id, Func("Popup_Titled").Bind(p))
    if (p.mode = "list")
        Fetch("https://www.youtube.com/oembed?format=json&url=" UrlEncode(pl[1].url), Func("Popup_ListInfo").Bind(p))
}

Popup_Sub(p) {
    if (p.mode = "one") {
        h4 := Item_Known(p.videos[1].url, "mp4"), h3 := Item_Known(p.videos[1].url, "mp3")
        p.badge := (h4 = "have" && h3 = "have") ? "Déjà téléchargée en MP4 et MP3" : (h4 = "have") ? "Déjà téléchargée en MP4" : (h3 = "have") ? "Déjà téléchargée en MP3" : (h4 != "" || h3 != "") ? "Déjà dans la file" : ""
        return
    }
    if (p.mode = "many") {
        t := p.dups = 0 ? "" : (p.dups = 1 ? "1 doublon ignoré" : p.dups " doublons ignorés")
        known := 0
        for i, x in p.videos
            if (Item_Known(x.url, "mp4") != "" || Item_Known(x.url, "mp3") != "")
                known++
        if (known)
            t .= (t = "" ? "" : ", ") known " déjà dans ta bibliothèque"
        p.sub := t = "" ? "Tout télécharger dans le même format ?" : t
        return
    }
    p.sub := "Télécharger toutes les vidéos ?"
}

QualityLabel(q) {
    if (q = "best")
        return "max"
    return InStr(q, "k") ? StrReplace(q, "k", " kb/s") : q "p"
}

Popup_Titled(p, title, author) {
    if (title != "")
        p.title := title, p.sub := author
    else if (p.title = p.videos[1].url)
        p.sub := "Titre indisponible"
    Popup_Draw(p)
}

Popup_ListInfo(p, ok, txt) {
    o := ok ? Json_Parse(txt) : ""
    p.title := (IsObject(o) && o.title != "") ? o.title : "Playlist YouTube"
    if (IsObject(o) && RegExMatch(o.thumbnail_url, "/vi/([\w-]{11})/", m))
        Popup_LoadThumb(p, 1, m1)
    Popup_Draw(p)
}

Popup_LoadThumb(p, i, id) {
    file := DataDir "\run\thumb_" id ".jpg"
    if (FileExist(file))
        Popup_ThumbDone(p, i, true, file)
    else
        Fetch("https://i.ytimg.com/vi/" id "/mqdefault.jpg", Func("Popup_ThumbDone").Bind(p, i), file)
}

Popup_ThumbDone(p, i, ok, file) {
    if (ok && FileExist(file))
        p.thumbs[i] := file, Popup_Draw(p)
}

Popup_Auth() {
    Popup_Open({kind: "auth", mode: "text", kicker: "Téléchargements en pause", title: "YouTube veut vérifier que tu n'es pas un robot"
        , sub: "Connecte-toi une fois, la file reprendra toute seule.", thumbs: [], seconds: 0, footer: []
        , buttons: [{act: "login", label: "Me connecter", primary: true}, {act: "close", label: "Plus tard"}]})
}

Popup_Toast(title, sub := "") {
    Popup_Open({kind: "toast", mode: "text", title: title, sub: sub, thumbs: [], buttons: [], footer: [], seconds: 3})
}

; --- Fenêtre ----------------------------------------------------------------------------------
Popup_Open(p) {
    global PopupGui
    Popup_Close()
    if (!GdipToken) {
        DllCall("LoadLibrary", "Str", "gdiplus", "Ptr")
        VarSetCapacity(si, 24, 0), NumPut(1, si, 0, "UInt")
        DllCall("gdiplus\GdiplusStartup", "Ptr*", tok, "Ptr", &si, "Ptr", 0)
        GdipToken := tok
    }
    p.open := true, p.scale := A_ScreenDPI / 96, p.hover := "", p.left := p.seconds * 1000, p.tick := A_TickCount, p.anim := 0
    p.w := 432
    p.h := p.mode = "text" ? (p.buttons.Length() ? 156 : (p.sub = "" ? 58 : 84)) : (p.mode = "one" && p.playlists.Length() ? 252 : 212)
    Pop := p
    Gui, YdPop:New, +AlwaysOnTop -Caption +ToolWindow +E0x80000 +E0x08000000 +HwndhPop
    PopHwnd := hPop
    Popup_Draw(p)
    Gui, YdPop:Show, NA, YouDlp
    Popup_Draw(p)
    if (p.kind = "links" && Cfg.popupKeys)
        Popup_Keys(true)
    SetTimer, Popup_Timer, 16
}

Popup_Keys(on) {
    static bound := false
    if (on = bound)
        return
    bound := on, st := on ? "On" : "Off"
    Hotkey, Left, Popup_KeyLeft, %st% UseErrorLevel
    Hotkey, Right, Popup_KeyRight, %st% UseErrorLevel
    Hotkey, Down, Popup_KeyDown, %st% UseErrorLevel
    Hotkey, Up, Popup_KeyUp, %st% UseErrorLevel
    Hotkey, Escape, Popup_KeyEsc, %st% UseErrorLevel
}

Popup_KeyLeft() {
    Popup_Do("mp4")
}

Popup_KeyRight() {
    Popup_Do("mp3")
}

Popup_KeyDown() {
    Popup_Do("custom")
}

Popup_KeyUp() {
    if (Pop.mode = "one" && Pop.playlists.Length())
        Popup_Do("whole")
}

Popup_KeyEsc() {
    Popup_Close()
}


Popup_Close() {
    Popup_Keys(false)
    SetTimer, Popup_Timer, Off
    if (PopHwnd)
        Gui, YdPop:Destroy
    PopHwnd := 0, Pop.open := false, Pop := {open: false}
}

Popup_Timer() {
    p := Pop
    if (!p.open)
        return
    now := A_TickCount, dt := now - p.tick, p.tick := now
    if (p.anim < 1) {
        p.anim := p.anim + dt / 170 > 1 ? 1 : p.anim + dt / 170
        Popup_Draw(p)
        return
    }
    SetTimer, Popup_Timer, 60
    ; Le compte à rebours s'arrête tant que la souris est sur la carte
    if (p.hover != "" || p.inside) {
        MouseGetPos,,, win
        if (win != PopHwnd)
            p.hover := "", p.inside := false, Popup_Draw(p)
        return
    }
    if (p.seconds > 0) {
        p.left -= dt
        if (p.left <= 0)
            Popup_Close()
        else if (now - p.drawn > 110)
            Popup_Draw(p)
    }
}

Popup_Mouse(wParam, lParam, msg, hwnd) {
    static cursorHand := 0
    if (hwnd != PopHwnd || !Pop.open)
        return
    p := Pop, x := (lParam & 0xFFFF) / p.scale - 24, y := (lParam >> 16 & 0xFFFF) / p.scale - 24, hit := ""
    for i, z in p.zones
        if (x >= z.x && x < z.x + z.w && y >= z.y && y < z.y + z.h)
            hit := z.act
    if (msg = 0x200) {
        p.inside := true
        if (hit != "") {
            if (!cursorHand)
                cursorHand := DllCall("LoadCursor", "Ptr", 0, "Ptr", 32649, "Ptr")
            DllCall("SetCursor", "Ptr", cursorHand)
        }
        if (hit != p.hover)
            p.hover := hit, Popup_Draw(p)
    } else if (hit != "") {
        p.click := hit
        SetTimer, Popup_Clicked, -10
    }
    return 0
}

Popup_Clicked() {
    if (Pop.click != "")
        Popup_Do(Pop.click)
}

Popup_Do(act) {
    p := Pop
    if (!p.open)
        return
    if (act = "whole") {
        p.whole := !p.whole, p.left := p.seconds * 1000
        Popup_Draw(p)
        return
    }
    Popup_Close()
    if (act = "login")
        Auth_Start()
    else if (act = "custom") {
        vids := (p.mode = "one" && p.whole) ? [] : p.videos, lists := []
        for i, x in p.playlists
            if (p.whole || (p.mode = "many" && x.video = ""))
                lists.Push(x)
        Pending := {videos: vids, playlists: lists, others: [], dups: p.dups}
        Bump()
        Open_Dashboard("?ajout=1")
    } else if (act = "mp4" || act = "mp3") {
        if (!p.whole) {
            if (p.mode = "one" && p.title != p.videos[1].url)
                p.videos[1].title := p.title
            r := Queue_AddMany(p.videos, act)
            n := 0
            for i, x in p.playlists
                if (p.mode = "many" && x.video = "")
                    n++, Playlist_Get(x.list, Func("Playlist_AddAll").Bind(act, true))
            if (r.added = 0 && r.skipped = 1)
                Popup_Toast("Déjà téléchargée ou déjà en file", p.title)
            else if (p.videos.Length())
                Popup_Toast(Added_Text(r), n ? "Lecture de " n " playlist" (n > 1 ? "s" : "") "…" : (p.mode = "one" ? p.title : ""))
            else
                Popup_Toast("Lecture des playlists…")
        } else {
            Popup_Toast("Lecture de la playlist…", p.mode = "list" ? p.title : "")
            for i, x in p.playlists
                Playlist_Get(x.list, Func("Playlist_AddAll").Bind(act, true))
        }
    }
}

; --- Dessin -----------------------------------------------------------------------------------
Popup_Draw(p) {
    if (!p.open || !PopHwnd)
        return
    p.drawn := A_TickCount
    s := p.scale, m := 24, W := Round((p.w + m * 2) * s), H := Round((p.h + m * 2) * s)
    dark := Theme_IsDark(), acc := AccentHex[Cfg.accent] ? AccentHex[Cfg.accent] : AccentHex.coral
    cBg := dark ? "FF1B1D1F" : "FFFFFFFF", cLine := dark ? "FF313437" : "FFE2E3E0", cTx := dark ? "FFF3F3F1" : "FF1A1C1D", cMut := dark ? "FFA3A7A9" : "FF676B6E"
    cBtn := dark ? "FF2A2D30" : "FFF1F1EE", cBtnH := dark ? "FF363A3E" : "FFE5E5E1", cAcc := "FF" acc

    VarSetCapacity(bi, 40, 0), NumPut(40, bi, 0, "UInt"), NumPut(W, bi, 4, "Int"), NumPut(-H, bi, 8, "Int"), NumPut(1, bi, 12, "UShort"), NumPut(32, bi, 14, "UShort")
    dc0 := DllCall("GetDC", "Ptr", 0, "Ptr"), dc := DllCall("CreateCompatibleDC", "Ptr", dc0, "Ptr")
    bmp := DllCall("CreateDIBSection", "Ptr", dc, "Ptr", &bi, "UInt", 0, "Ptr*", bits, "Ptr", 0, "UInt", 0, "Ptr")
    old := DllCall("SelectObject", "Ptr", dc, "Ptr", bmp, "Ptr")
    DllCall("gdiplus\GdipCreateFromHDC", "Ptr", dc, "Ptr*", g)
    DllCall("gdiplus\GdipSetSmoothingMode", "Ptr", g, "Int", 4)
    DllCall("gdiplus\GdipSetTextRenderingHint", "Ptr", g, "Int", 4)
    DllCall("gdiplus\GdipSetInterpolationMode", "Ptr", g, "Int", 7)
    DllCall("gdiplus\GdipScaleWorldTransform", "Ptr", g, "Float", s, "Float", s, "Int", 0)
    DllCall("gdiplus\GdipTranslateWorldTransform", "Ptr", g, "Float", m, "Float", m, "Int", 0)

    Loop, 11
        G_Round(g, -11 + A_Index, -7 + A_Index, p.w + 22 - A_Index * 2, p.h + 22 - A_Index * 2, 25 - A_Index, "0" (dark ? "7" : "4") "000000")
    G_Round(g, 0, 0, p.w, p.h, 14, cLine)
    G_Round(g, 1, 1, p.w - 2, p.h - 2, 13, cBg)
    p.zones := [], x := 18, inner := p.w - 36

    if (p.mode = "text") {
        y := 18
        if (p.kicker != "")
            G_Text(g, p.kicker, x, y, inner, 18, 12, cAcc, 1), y += 21
        G_Text(g, p.title, x, y, inner - 24, 22, 15, cTx, 1)
        G_Text(g, p.sub, x, y + 24, inner, 20, 13, cMut)
        by := p.h - 52, bh := 36
    } else {
        G_Text(g, p.kicker, x, 14, inner - 30, 18, 12, cAcc, 1)
        G_Text(g, "×", p.w - 40, 8, 24, 26, 19, p.hover = "close" ? cTx : cMut, 0, 1)
        p.zones.Push({x: p.w - 44, y: 4, w: 40, h: 34, act: "close"})
        ty := 42, tw := 124, th := 70, tx := x
        if (p.mode = "many") {
            ; Pile de miniatures : la première devant
            n := p.videos.Length() > 3 ? 3 : (p.videos.Length() ? p.videos.Length() : 1), tw := 108, th := 61
            Loop, %n% {
                i := n - A_Index + 1
                G_Thumb(g, p.thumbs[i], x + (i - 1) * 9, ty + (n - i) * 4.5, tw, th, cBtn, cBg)
            }
            tw := 108 + (n - 1) * 9
        } else
            G_Thumb(g, p.thumbs[1], x, ty, tw, th, cBtn, cBg)
        lx := x + tw + 14, lw := p.w - lx - 18
        used := G_Text(g, p.title, lx, ty - 1, lw, p.badge != "" ? 40 : 40, 15, cTx, 1)
        G_Text(g, p.badge != "" ? p.badge : p.sub, lx, ty + 1 + used, lw, p.mode = "one" ? 20 : 36, 13, p.badge != "" ? cAcc : cMut)
        by := 128
        if (p.mode = "one" && p.playlists.Length()) {
            ; Choix : cette vidéo ou toute la playlist
            half := inner / 2
            G_Round(g, x, by, inner, 32, 9, cBtn)
            G_Round(g, x + (p.whole ? half : 0) + 3, by + 3, half - 6, 26, 7, dark ? "FF44494D" : "FFFFFFFF")
            G_Text(g, "Cette vidéo", x, by + 7, half, 18, 13, p.whole ? cMut : cTx, 1, 1)
            G_Text(g, "Toute la playlist  ↑", x + half, by + 7, half, 18, 13, p.whole ? cTx : cMut, 1, 1)
            p.zones.Push({x: x, y: by, w: inner, h: 32, act: "whole"})
            by += 42
        }
        bh := 42
    }

    n := p.buttons.Length()
    if (n) {
        bw := (inner - 10 * (n - 1)) / n
        for i, b in p.buttons {
            bx := x + (i - 1) * (bw + 10), hot := (p.hover = b.act)
            if (b.primary)
                G_Round(g, bx, by, bw, bh, 9, cAcc)
            else
                G_Round(g, bx, by, bw, bh, 9, hot ? cAcc : cBtn)
            ink := (b.primary || hot) ? "FFFFFFFF" : cTx, soft := (b.primary || hot) ? "D8FFFFFF" : cMut
            if (b.detail != "") {
                many := (p.mode != "one" || p.whole)
                G_Text(g, (many ? "Tout en " : "") (many ? (b.act = "mp4" ? "vidéo" : "audio") : b.label), bx + 14, by + 5, bw - 50, 18, 13, ink, 1)
                G_Text(g, b.detail, bx + 14, by + 21, bw - 50, 16, 11, soft)
                if (Cfg.popupKeys)
                    G_Text(g, b.key, bx + bw - 36, by + 11, 24, 20, 14, soft, 0, 1)
            } else
                G_Text(g, b.label, bx, by + (bh - 19) / 2, bw, 20, 13, ink, 1, 1)
            p.zones.Push({x: bx, y: by, w: bw, h: bh, act: b.act})
        }
    }
    if (p.footer.Length()) {
        f := p.footer[1], fy := p.h - 32
        G_Text(g, f.label (Cfg.popupKeys ? "  " f.key : ""), x, fy, 200, 18, 12, p.hover = f.act ? cTx : cMut, 1)
        p.zones.Push({x: x - 6, y: fy - 8, w: 190, h: 34, act: f.act})
        if (Cfg.popupKeys)
            G_Text(g, "Échap pour ignorer", p.w - 178, fy, 160, 18, 12, cMut, 0, 2)
    }
    if (p.seconds > 0 && p.kind = "links") {
        r := p.left / (p.seconds * 1000)
        G_Round(g, 14, p.h - 3.5, Max2((p.w - 28) * r, 3), 2, 1, "A0" acc)
    }

    ; Position : coin bas droit, avec un léger glissement à l'ouverture
    SysGet, wa, MonitorWorkArea
    ease := 1 - (1 - p.anim) ** 3
    px := waRight - W + Round((m - 16) * s), py := waBottom - H + Round((m - 16 + (1 - ease) * 18) * s)
    VarSetCapacity(pt, 8), NumPut(px, pt, 0, "Int"), NumPut(py, pt, 4, "Int")
    VarSetCapacity(sz, 8), NumPut(W, sz, 0, "Int"), NumPut(H, sz, 4, "Int")
    VarSetCapacity(z0, 8, 0)
    DllCall("UpdateLayeredWindow", "Ptr", PopHwnd, "Ptr", 0, "Ptr", &pt, "Ptr", &sz, "Ptr", dc, "Ptr", &z0, "UInt", 0, "UInt*", Round(255 * ease) << 16 | 1 << 24, "UInt", 2)
    DllCall("gdiplus\GdipDeleteGraphics", "Ptr", g)
    DllCall("SelectObject", "Ptr", dc, "Ptr", old), DllCall("DeleteObject", "Ptr", bmp), DllCall("DeleteDC", "Ptr", dc), DllCall("ReleaseDC", "Ptr", 0, "Ptr", dc0)
}

G_Path(x, y, w, h, r) {
    d := r * 2
    DllCall("gdiplus\GdipCreatePath", "Int", 0, "Ptr*", path)
    DllCall("gdiplus\GdipAddPathArc", "Ptr", path, "Float", x, "Float", y, "Float", d, "Float", d, "Float", 180, "Float", 90)
    DllCall("gdiplus\GdipAddPathArc", "Ptr", path, "Float", x + w - d, "Float", y, "Float", d, "Float", d, "Float", 270, "Float", 90)
    DllCall("gdiplus\GdipAddPathArc", "Ptr", path, "Float", x + w - d, "Float", y + h - d, "Float", d, "Float", d, "Float", 0, "Float", 90)
    DllCall("gdiplus\GdipAddPathArc", "Ptr", path, "Float", x, "Float", y + h - d, "Float", d, "Float", d, "Float", 90, "Float", 90)
    DllCall("gdiplus\GdipClosePathFigure", "Ptr", path)
    return path
}

G_Round(g, x, y, w, h, r, argb) {
    if (r * 2 > h)
        r := h / 2
    if (r * 2 > w)
        r := w / 2
    path := G_Path(x, y, w, h, r)
    DllCall("gdiplus\GdipCreateSolidFill", "UInt", "0x" argb, "Ptr*", br)
    DllCall("gdiplus\GdipFillPath", "Ptr", g, "Ptr", br, "Ptr", path)
    DllCall("gdiplus\GdipDeleteBrush", "Ptr", br), DllCall("gdiplus\GdipDeletePath", "Ptr", path)
}

G_Thumb(g, file, x, y, w, h, bg, edge) {
    G_Round(g, x - 1.5, y - 1.5, w + 3, h + 3, 8, edge)
    G_Round(g, x, y, w, h, 7, bg)
    if (file = "")
        return
    DllCall("gdiplus\GdipCreateBitmapFromFile", "WStr", file, "Ptr*", img)
    if (!img)
        return
    ; Pinceau-texture : contrairement à un découpage, les coins restent lissés
    DllCall("gdiplus\GdipGetImageWidth", "Ptr", img, "UInt*", iw), DllCall("gdiplus\GdipGetImageHeight", "Ptr", img, "UInt*", ih)
    DllCall("gdiplus\GdipCreateTexture", "Ptr", img, "Int", 0, "Ptr*", br)
    DllCall("gdiplus\GdipTranslateTextureTransform", "Ptr", br, "Float", x, "Float", y, "Int", 0)
    DllCall("gdiplus\GdipScaleTextureTransform", "Ptr", br, "Float", w / iw, "Float", h / ih, "Int", 0)
    path := G_Path(x, y, w, h, 7)
    DllCall("gdiplus\GdipFillPath", "Ptr", g, "Ptr", br, "Ptr", path)
    DllCall("gdiplus\GdipDeletePath", "Ptr", path), DllCall("gdiplus\GdipDeleteBrush", "Ptr", br), DllCall("gdiplus\GdipDisposeImage", "Ptr", img)
}

; align : 0 gauche, 1 centre, 2 droite. Renvoie la hauteur occupée.
G_Text(g, txt, x, y, w, h, size, argb, bold := 0, align := 0) {
    static fam := {}
    if (txt = "")
        return 0
    name := bold ? "Segoe UI Semibold" : "Segoe UI"
    if (!fam[name]) {
        if (DllCall("gdiplus\GdipCreateFontFamilyFromName", "WStr", name, "Ptr", 0, "Ptr*", f))
            DllCall("gdiplus\GdipGetGenericFontFamilySansSerif", "Ptr*", f)
        fam[name] := f
    }
    DllCall("gdiplus\GdipCreateFont", "Ptr", fam[name], "Float", size, "Int", 0, "Int", 2, "Ptr*", font)
    DllCall("gdiplus\GdipCreateStringFormat", "Int", h < size * 2 ? 0x1000 : 0, "Int", 0, "Ptr*", fmt)
    DllCall("gdiplus\GdipSetStringFormatAlign", "Ptr", fmt, "Int", align)
    DllCall("gdiplus\GdipSetStringFormatTrimming", "Ptr", fmt, "Int", 3)
    DllCall("gdiplus\GdipCreateSolidFill", "UInt", "0x" argb, "Ptr*", br)
    VarSetCapacity(rc, 16), NumPut(x, rc, 0, "Float"), NumPut(y, rc, 4, "Float"), NumPut(w, rc, 8, "Float"), NumPut(h, rc, 12, "Float")
    VarSetCapacity(bb, 16, 0)
    DllCall("gdiplus\GdipMeasureString", "Ptr", g, "WStr", txt, "Int", -1, "Ptr", font, "Ptr", &rc, "Ptr", fmt, "Ptr", &bb, "UInt*", 0, "UInt*", 0)
    DllCall("gdiplus\GdipDrawString", "Ptr", g, "WStr", txt, "Int", -1, "Ptr", font, "Ptr", &rc, "Ptr", fmt, "Ptr", br)
    DllCall("gdiplus\GdipDeleteBrush", "Ptr", br), DllCall("gdiplus\GdipDeleteStringFormat", "Ptr", fmt), DllCall("gdiplus\GdipDeleteFont", "Ptr", font)
    return NumGet(bb, 12, "Float")
}

Theme_IsDark() {
    if (Cfg.theme = "light")
        return false
    if (Cfg.theme = "system") {
        RegRead, light, HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize, AppsUseLightTheme
        return light = 0 && !ErrorLevel
    }
    return true
}
