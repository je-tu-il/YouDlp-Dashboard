import asyncio
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

import websockets

ROOT_DIR = Path(__file__).resolve().parent.parent
AUTH_PROFILE = ROOT_DIR / "db" / "yt_auth_profile"
COOKIES_OUT = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT_DIR / "db" / "cookies.txt"
NOTIFY_PS1 = ROOT_DIR / "scripts" / "yt_notify.ps1"
CDP_PORT = 9229


def find_browser_exe() -> str:
    candidates = [
        os.environ.get("BRAVE_PORTABLE_EXE", ""),
        r"E:\App\All\Navigateur\App\brave-portable\app\brave.exe",
        shutil.which("brave") or "",
        shutil.which("msedge") or "",
        shutil.which("chrome") or "",
    ]
    for c in candidates:
        if c and Path(c).exists():
            return c
    return r"E:\App\All\Navigateur\App\brave-portable\app\brave.exe"


def notify(title: str, msg: str, button: str = "", url: str = "") -> None:
    if not NOTIFY_PS1.exists():
        return
    cmd = [
        "powershell",
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        str(NOTIFY_PS1),
        "-Title",
        title,
        "-Message",
        msg,
        "-ButtonText",
        button,
        "-ActionUrl",
        url,
    ]
    subprocess.run(cmd, check=False)


def write_netscape_cookies(cookies: list[dict], out_path: Path) -> int:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    lines = ["# Netscape HTTP Cookie File\n"]
    for c in cookies:
        domain = c.get("domain", "")
        if not any(d in domain for d in ("youtube.com", "google.com", "ytimg.com")):
            continue
        include_sub = "TRUE" if domain.startswith(".") else "FALSE"
        path = c.get("path", "/")
        secure = "TRUE" if c.get("secure") else "FALSE"
        expires = int(c.get("expires", 0) or 0)
        if expires < 0:
            expires = 0
        name = c.get("name", "")
        value = c.get("value", "")
        lines.append(f"{domain}\t{include_sub}\t{path}\t{secure}\t{expires}\t{name}\t{value}\n")
    out_path.write_text("".join(lines), encoding="utf-8")
    return len(lines) - 1


async def fetch_cookies_over_cdp(ws) -> list[dict]:
    await ws.send(json.dumps({"id": 1, "method": "Storage.getCookies"}))
    raw = await ws.recv()
    data = json.loads(raw)
    return data.get("result", {}).get("cookies", [])


async def wait_for_youtube_cookies() -> list[dict] | None:
    deadline = time.time() + 300
    ws_url = None
    while time.time() < deadline:
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{CDP_PORT}/json/version", timeout=2) as r:
                info = json.loads(r.read().decode("utf-8"))
                ws_url = info.get("webSocketDebuggerUrl")
                if ws_url:
                    break
        except Exception:
            await asyncio.sleep(0.5)

    if not ws_url:
        return None

    async with websockets.connect(ws_url, max_size=10 * 1024 * 1024) as ws:
        while time.time() < deadline:
            cookies = await fetch_cookies_over_cdp(ws)
            yt_names = {
                c["name"]
                for c in cookies
                if "youtube.com" in c.get("domain", "")
            }
            if {"SID", "SAPISID"}.issubset(yt_names) or "LOGIN_INFO" in yt_names:
                await asyncio.sleep(2)
                return await fetch_cookies_over_cdp(ws)
            await asyncio.sleep(2)
    return None


def main() -> int:
    has_profile = (AUTH_PROFILE / "Default").exists()
    AUTH_PROFILE.mkdir(parents=True, exist_ok=True)
    start_url = (
        "https://www.youtube.com/"
        if has_profile
        else "https://accounts.google.com/ServiceLogin?service=youtube&continue=https://www.youtube.com/"
    )
    proc = subprocess.Popen(
        [
            find_browser_exe(),
            f"--user-data-dir={AUTH_PROFILE}",
            f"--remote-debugging-port={CDP_PORT}",
            "--new-window",
            start_url,
        ]
    )
    try:
        cookies = asyncio.run(wait_for_youtube_cookies())
        if cookies:
            count = write_netscape_cookies(cookies, COOKIES_OUT)
            notify(
                "Cookies YouTube enregistrés",
                f"Connexion réussie ({count} cookies exportés dans YouDlp Dashboard).",
            )
            return 0
        notify(
            "Connexion YouTube expirée",
            "Temps dépassé avant la détection de la connexion.",
        )
        return 1
    finally:
        try:
            proc.terminate()
        except Exception:
            pass


if __name__ == "__main__":
    sys.exit(main())
