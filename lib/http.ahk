; ------------------------------------------------------------------------------
; SERVEUR HTTP LOCAL (non bloquant)
; - n'écoute que sur 127.0.0.1 et ::1 : jamais visible depuis le réseau
; - envoi par morceaux piloté par FD_WRITE : une vidéo lue ne fige jamais l'appli
; ------------------------------------------------------------------------------
global HTTP_MSG := 0x9987
global HttpConns := {}
global HttpListeners := {}
global HttpNextId := 1

Http_Start(port) {
    static init := false
    if (!init) {
        DllCall("LoadLibrary", "Str", "Ws2_32", "Ptr")
        VarSetCapacity(wsa, 512, 0)
        if (DllCall("Ws2_32\WSAStartup", "UShort", 0x0202, "Ptr", &wsa))
            return false
        OnMessage(HTTP_MSG, "Http_OnSocket", 200)
        init := true
    }
    netPort := DllCall("Ws2_32\htons", "UShort", port, "UShort")

    VarSetCapacity(sa4, 16, 0)
    NumPut(2, sa4, 0, "UShort"), NumPut(netPort, sa4, 2, "UShort"), NumPut(0x0100007F, sa4, 4, "UInt")
    if (!Http_Listen(2, sa4, 16))
        return false

    ; ::1 évite le délai de repli du navigateur quand "localhost" est résolu en IPv6 (facultatif)
    VarSetCapacity(sa6, 28, 0)
    NumPut(23, sa6, 0, "UShort"), NumPut(netPort, sa6, 2, "UShort"), NumPut(1, sa6, 23, "UChar")
    Http_Listen(23, sa6, 28)
    return true
}

Http_Listen(family, ByRef sa, size) {
    s := DllCall("Ws2_32\socket", "Int", family, "Int", 1, "Int", 6, "Ptr")
    if (s = -1)
        return false
    if (DllCall("Ws2_32\bind", "Ptr", s, "Ptr", &sa, "Int", size)
        || DllCall("Ws2_32\listen", "Ptr", s, "Int", 64)
        || DllCall("Ws2_32\WSAAsyncSelect", "Ptr", s, "Ptr", A_ScriptHwnd, "UInt", HTTP_MSG, "Int", 8)) {
        DllCall("Ws2_32\closesocket", "Ptr", s)
        return false
    }
    HttpListeners[s] := true
    return true
}

Http_Stop() {
    for s in HttpListeners
        DllCall("Ws2_32\closesocket", "Ptr", s)
    HttpListeners := {}
}

Http_OnSocket(wParam, lParam) {
    Critical
    ev := lParam & 0xFFFF
    if (ev = 8) {
        s := DllCall("Ws2_32\accept", "Ptr", wParam, "Ptr", 0, "Ptr", 0, "Ptr")
        if (s = -1)
            return 0
        VarSetCapacity(opt, 4, 0), NumPut(1048576, opt, 0, "Int")
        DllCall("Ws2_32\setsockopt", "Ptr", s, "Int", 0xFFFF, "Int", 0x1001, "Ptr", &opt, "Int", 4)
        HttpConns[s] := {sock: s, id: HttpNextId++, head: "", state: "read", busy: false, outLen: 0, outPos: 0, left: 0, file: ""}
        DllCall("Ws2_32\WSAAsyncSelect", "Ptr", s, "Ptr", A_ScriptHwnd, "UInt", HTTP_MSG, "Int", 1 | 2 | 32)
        return 0
    }
    c := HttpConns[wParam]
    if (!IsObject(c))
        return 0
    if (ev = 1)
        Http_Read(c)
    else if (ev = 2)
        Http_Pump(c)
    else if (ev = 32)
        Http_Close(c)
    return 0
}

Http_Read(c) {
    static buf, ready := false
    if (!ready)
        VarSetCapacity(buf, 65536, 0), ready := true
    n := DllCall("Ws2_32\recv", "Ptr", c.sock, "Ptr", &buf, "Int", 65536, "Int", 0)
    if (n = 0)
        return Http_Close(c)
    if (n < 0 || c.state != "read")
        return
    ; Latin-1 = un caractère par octet : l'UTF-8 n'est décodé qu'une fois le corps complet
    c.head .= StrGet(&buf, n, "CP28591")
    sep := InStr(c.head, "`r`n`r`n")
    if (!sep) {
        if (StrLen(c.head) > 65536)
            Http_Close(c)
        return
    }
    headers := SubStr(c.head, 1, sep - 1)
    need := RegExMatch(headers, "i)\nContent-Length:\s*(\d+)", m) ? m1 + 0 : 0
    if (need > 8388608)
        return Http_Close(c)
    if (StrLen(c.head) - sep - 3 < need)
        return
    raw := SubStr(c.head, sep + 4, need)
    c.head := "", c.state := "route"
    body := ""
    if (raw != "") {
        VarSetCapacity(b, StrLen(raw) + 1, 0)
        StrPut(raw, &b, StrLen(raw) + 1, "CP28591")
        body := StrGet(&b, "UTF-8")
    }
    if (!RegExMatch(headers, "^(\S+) (\S+)", r))
        return Http_Close(c)
    q := InStr(r2, "?")
    req := {method: r1, path: q ? SubStr(r2, 1, q - 1) : r2, query: q ? SubStr(r2, q + 1) : "", headers: headers, body: body}

    ; Refuse tout ce qui ne vient pas de la page locale (sites web tiers, DNS rebinding)
    host := RegExMatch(headers, "i)\nHost:\s*([^\r\n]+)", h) ? h1 : ""
    origin := RegExMatch(headers, "i)\nOrigin:\s*([^\r\n]+)", o) ? o1 : ""
    localHost := "i)^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$"
    okOrigin := (origin = "" || RegExMatch(origin, "i)^https?://(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$") || RegExMatch(origin, "i)^(chrome|moz)-extension://"))
    if (!RegExMatch(host, localHost) || !okOrigin)
        return Http_Reply(c, "403 Forbidden", "text/plain", "Accès local uniquement")
    c.cors := RegExMatch(origin, "i)^(chrome|moz)-extension://") ? origin : ""
    App_Route(c, req)
}

Http_Reply(c, status, type, text, extra := "") {
    if (c.closed)
        return
    len := StrPut(text, "UTF-8") - 1
    head := "HTTP/1.1 " status "`r`nConnection: close`r`nX-Content-Type-Options: nosniff`r`nCache-Control: no-store`r`nContent-Type: " type "; charset=utf-8`r`nContent-Length: " len "`r`n"
    if (c.cors != "")
        head .= "Access-Control-Allow-Origin: " c.cors "`r`nAccess-Control-Allow-Headers: Content-Type`r`n"
    Http_SetOut(c, head . extra . "`r`n" . text)
    c.state := "send"
    Http_Pump(c)
}

Http_Json(c, json) {
    Http_Reply(c, "200 OK", "application/json", json)
}

Http_SetOut(c, text) {
    size := StrPut(text, "UTF-8")
    c.SetCapacity("buf", Max2(size, 262144))
    StrPut(text, c.GetAddress("buf"), size, "UTF-8")
    c.outLen := size - 1, c.outPos := 0
}

Http_File(c, path, type, headers, cache := "no-cache") {
    f := FileOpen(path, "r")
    if (!IsObject(f))
        return Http_Reply(c, "404 Not Found", "text/plain", "Introuvable")
    total := f.Length, from := 0, to := total - 1, status := "200 OK", range := ""
    if (RegExMatch(headers, "i)\nRange:\s*bytes=(\d*)-(\d*)", r) && (r1 != "" || r2 != "")) {
        if (r1 = "")
            from := Max2(total - r2, 0)
        else {
            from := r1 + 0
            if (r2 != "" && r2 + 0 < to)
                to := r2 + 0
        }
        if (from >= total || from > to) {
            f.Close()
            return Http_Reply(c, "416 Range Not Satisfiable", "text/plain", "", "Content-Range: bytes */" total "`r`n")
        }
        status := "206 Partial Content", range := "Content-Range: bytes " from "-" to "/" total "`r`n"
    }
    Http_SetOut(c, "HTTP/1.1 " status "`r`nConnection: close`r`nAccept-Ranges: bytes`r`nX-Content-Type-Options: nosniff`r`nCache-Control: " cache "`r`nContent-Type: " type "`r`n" range "Content-Length: " (to - from + 1) "`r`n`r`n")
    f.Seek(from)
    c.file := f, c.left := to - from + 1, c.state := "send"
    Http_Pump(c)
}

; Envoie tant que Windows accepte ; reprend tout seul au prochain FD_WRITE
Http_Pump(c) {
    if (c.busy || c.closed || c.state != "send")
        return
    c.busy := true, budget := 4194304
    Loop {
        if (c.outPos >= c.outLen) {
            if (c.left <= 0) {
                c.busy := false
                return Http_Close(c)
            }
            want := c.left < 262144 ? c.left : 262144
            got := c.file.RawRead(c.GetAddress("buf") + 0, want)
            if (!got) {
                c.busy := false
                return Http_Close(c)
            }
            c.left -= got, c.outLen := got, c.outPos := 0
        }
        sent := DllCall("Ws2_32\send", "Ptr", c.sock, "Ptr", c.GetAddress("buf") + c.outPos, "Int", c.outLen - c.outPos, "Int", 0)
        if (sent < 0) {
            wouldBlock := (A_LastError = 10035)
            c.busy := false
            if (!wouldBlock)
                Http_Close(c)
            return
        }
        c.outPos += sent, budget -= sent
        if (budget <= 0) {
            ; Laisse respirer l'interface puis continue
            c.busy := false
            DllCall("PostMessage", "Ptr", A_ScriptHwnd, "UInt", HTTP_MSG, "Ptr", c.sock, "Ptr", 2)
            return
        }
    }
}

Http_Close(c) {
    if (c.closed)
        return
    c.closed := true
    if (IsObject(c.file))
        c.file.Close()
    c.file := ""
    HttpConns.Delete(c.sock)
    DllCall("Ws2_32\WSAAsyncSelect", "Ptr", c.sock, "Ptr", A_ScriptHwnd, "UInt", 0, "Int", 0)
    DllCall("Ws2_32\closesocket", "Ptr", c.sock)
}

Http_Query(req, name) {
    if (RegExMatch(req.query, "(?:^|&)" name "=([^&]*)", m))
        return UrlDecode(StrReplace(m1, "+", " "))
    return ""
}

UrlDecode(str) {
    if (!InStr(str, "%"))
        return str
    VarSetCapacity(buf, StrPut(str, "UTF-8") + 1, 0)
    i := 1, n := 0, len := StrLen(str)
    while (i <= len) {
        ch := SubStr(str, i, 1)
        if (ch = "%" && RegExMatch(SubStr(str, i + 1, 2), "i)^[0-9a-f]{2}$")) {
            NumPut("0x" . SubStr(str, i + 1, 2), buf, n, "UChar"), n++, i += 3
        } else {
            n += StrPut(ch, &buf + n, "UTF-8") - 1, i++
        }
    }
    NumPut(0, buf, n, "UChar")
    return StrGet(&buf, "UTF-8")
}

UrlEncode(str) {
    VarSetCapacity(buf, StrPut(str, "UTF-8"), 0)
    len := StrPut(str, &buf, "UTF-8") - 1, out := ""
    Loop, %len%
    {
        b := NumGet(buf, A_Index - 1, "UChar"), ch := Chr(b)
        out .= (b < 128 && RegExMatch(ch, "[A-Za-z0-9\-_.~]")) ? ch : Format("%{:02X}", b)
    }
    return out
}

Max2(a, b) {
    return a > b ? a : b
}

; ------------------------------------------------------------------------------
; REQUETES SORTANTES ASYNCHRONES : Fetch(url, Func("cb").Bind(...)) -> cb(..., ok, texteOuChemin)
; ------------------------------------------------------------------------------
global FetchJobs := []

Fetch(url, callback, saveTo := "", timeout := 9000) {
    try {
        ComObjError(true)
        req := ComObjCreate("WinHttp.WinHttpRequest.5.1")
        req.SetTimeouts(4000, 4000, 5000, 8000)
        req.Open("GET", url, true)
        req.SetRequestHeader("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64)")
        req.Send()
        FetchJobs.Push({req: req, cb: callback, file: saveTo, until: A_TickCount + timeout})
        SetTimer, FetchTimer, 40
    } catch e {
        callback.Call(false, "")
    }
    ComObjError(false)
}

FetchTimer() {
    static running := false
    if (running)
        return
    running := true
    i := 1
    while (i <= FetchJobs.Length()) {
        fj := FetchJobs[i], done := false, ok := false, out := ""
        ComObjError(true)
        try {
            if (fj.req.WaitForResponse(0)) {
                done := true
                if (fj.req.Status = 200) {
                    st := ComObjCreate("ADODB.Stream")
                    st.Type := 1
                    st.Open()
                    st.Write(fj.req.ResponseBody)
                    if (fj.file != "") {
                        st.SaveToFile(fj.file, 2)
                        out := fj.file
                    } else {
                        st.Position := 0
                        st.Type := 2
                        st.Charset := "utf-8"
                        out := st.ReadText()
                    }
                    st.Close()
                    ok := true
                }
            }
        } catch e {
            done := true
        }
        ComObjError(false)
        if (!done && A_TickCount > fj.until)
            done := true
        if (done) {
            FetchJobs.RemoveAt(i)
            fj.cb.Call(ok, out)
        } else
            i++
    }
    if (FetchJobs.Length() = 0)
        SetTimer, FetchTimer, Off
    running := false
}
