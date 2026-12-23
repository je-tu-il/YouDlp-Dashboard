; ------------------------------------------------------------------------------
; JSON : lecture (Json_Parse) et échappement (JsonEscape)
; ------------------------------------------------------------------------------
JsonEscape(str) {
    if (str = "")
        return ""
    str := StrReplace(str, "\", "\\")
    str := StrReplace(str, """", "\""")
    str := StrReplace(str, "`r", "")
    str := StrReplace(str, "`n", "\n")
    str := StrReplace(str, "`t", "\t")
    return RegExReplace(str, "[\x00-\x1F]", "")
}

; "clé":"texte"
JS(key, val) {
    return """" key """:""" JsonEscape(val) """"
}

; "clé":nombre (0 si la valeur n'est pas un nombre)
JN(key, val) {
    if val is not number
        val := 0
    return """" key """:" (val + 0)
}

; "clé":true/false
JB(key, val) {
    return """" key """:" (val ? "true" : "false")
}

; Renvoie un objet, une valeur simple, ou "" si le texte est invalide
Json_Parse(text) {
    at := 1
    try {
        return Json_Value(text, at)
    } catch e {
        return ""
    }
}

Json_Value(ByRef s, ByRef pos) {
    pos := RegExMatch(s, "\S",, pos)
    if (!pos)
        throw Exception("JSON tronqué")
    c := SubStr(s, pos, 1)
    if (c = "{") {
        obj := {}
        pos++
        Loop {
            pos := RegExMatch(s, "[^\s,]",, pos)
            if (!pos)
                throw Exception("JSON tronqué")
            if (SubStr(s, pos, 1) = "}") {
                pos++
                return obj
            }
            key := Json_String(s, pos)
            pos := InStr(s, ":", false, pos)
            if (!pos)
                throw Exception("JSON invalide")
            pos++
            val := Json_Value(s, pos)
            if (key != "base")
                obj[key] := val
        }
    }
    if (c = "[") {
        arr := []
        pos++
        Loop {
            pos := RegExMatch(s, "[^\s,]",, pos)
            if (!pos)
                throw Exception("JSON tronqué")
            if (SubStr(s, pos, 1) = "]") {
                pos++
                return arr
            }
            arr.Push(Json_Value(s, pos))
        }
    }
    if (c = """")
        return Json_String(s, pos)
    if (RegExMatch(s, "A)(true|false|null|-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?)", m, pos)) {
        pos += StrLen(m)
        if (m = "true")
            return 1
        if (m = "false")
            return 0
        if (m = "null")
            return ""
        return m + 0
    }
    throw Exception("JSON invalide")
}

Json_String(ByRef s, ByRef pos) {
    if (SubStr(s, pos, 1) != """")
        throw Exception("Chaîne attendue")
    start := pos + 1
    p := start
    Loop {
        p := InStr(s, """", false, p)
        if (!p)
            throw Exception("Chaîne non terminée")
        n := 0
        while (p - 1 - n >= start && SubStr(s, p - 1 - n, 1) = "\")
            n++
        if (Mod(n, 2) = 0)
            break
        p++
    }
    raw := SubStr(s, start, p - start)
    pos := p + 1
    if (!InStr(raw, "\"))
        return raw
    out := "", i := 1
    while (j := InStr(raw, "\", false, i)) {
        out .= SubStr(raw, i, j - i)
        e := SubStr(raw, j + 1, 1)
        i := j + 2
        if (e == "u") {
            out .= Chr("0x" . SubStr(raw, j + 2, 4))
            i := j + 6
        } else if (e == "n")
            out .= "`n"
        else if (e == "t")
            out .= "`t"
        else if (e == "r")
            out .= "`r"
        else if (e == "b" || e == "f")
            out .= ""
        else
            out .= e
    }
    return out . SubStr(raw, i)
}
