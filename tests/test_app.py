"""Tests d'intégration de YouDlp Dashboard.

Lance la vraie application dans un dossier temporaire (jamais les données de l'utilisateur) et l'interroge par HTTP.
Usage : python tests/test_app.py          (AHK_DIR = dossier d'AutoHotkey 1.1 si besoin)
"""
import functools, http.server, json, os, shutil, socket, subprocess, sys, tempfile, threading, time, unittest, urllib.error, urllib.parse, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
AHK_DIR = Path(os.environ.get("AHK_DIR", r"E:\App\All\Utilitaire\App\AutoHotkey_1.1.24.02.zip_extrait"))
AHK = os.environ.get("AHK_EXE") or str(AHK_DIR / "AutoHotkey.exe")


@functools.cache
def fake_ytdlp():
    """Compilé une seule fois : Ahk2Exe ne supporte pas plusieurs compilations en même temps (run.sh fournit FAKE_YTDLP)."""
    if os.environ.get("FAKE_YTDLP"): return os.environ["FAKE_YTDLP"]
    out = Path(tempfile.mkdtemp(prefix="youdlp_fake_")) / "yt-dlp.exe"
    subprocess.run([AHK_DIR / "Compiler/Ahk2Exe.exe", "/in", ROOT / "tests/fake_ytdlp.ahk", "/out", out, "/bin", AHK_DIR / "Compiler/Unicode 64-bit.bin"], check=True, timeout=30)
    return out


class App:
    def __init__(self, real=False):
        with socket.socket() as k: k.bind(("127.0.0.1", 0)); port = k.getsockname()[1]
        self.port, self.dir = port, Path(tempfile.mkdtemp(prefix="youdlp_test_"))
        self.data = self.dir / "Données & 100% l'été"  # chemin volontairement pénible
        for d in ("db", "bin", "run"): (self.data / d).mkdir(parents=True)
        self.mp4, self.mp3 = self.dir / "Vidéos d'été", self.dir / "Musiques"
        self.mp4.mkdir(); self.mp3.mkdir()
        self.bin = Path(os.environ.get("YOUDLP_TEST_BIN", ROOT / "bin")) if real else self.data / "bin"
        if real: pass
        else:
            shutil.copy(fake_ytdlp(), self.data / "bin/yt-dlp.exe")
            for t in ("ffmpeg.exe", "deno.exe"): (self.data / "bin" / t).write_bytes(b"faux")
        self.ini(General=dict(ClipboardMonitor=0, Notifications=0, AutoUpdate=0), Paths=dict(MP4=self.mp4, MP3=self.mp3))
        self.start()

    def ini(self, **sections):
        txt = "".join(f"[{s}]\r\n" + "".join(f"{k}={v}\r\n" for k, v in kv.items()) for s, kv in sections.items())
        (self.data / "db/settings.ini").write_text(txt, encoding="utf-16")

    def start(self):
        env = dict(os.environ, YOUDLP_TEST=str(self.port), YOUDLP_PORT=str(self.port), YOUDLP_DATA=str(self.data), YOUDLP_BIN=str(self.bin))
        self.proc = subprocess.Popen([AHK, "/ErrorStdOut", str(ROOT / "main.ahk")], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.until(lambda: self.get("/api/state"), 15)

    def kill(self):
        self.proc.kill(); self.proc.wait()

    def close(self):
        subprocess.run(["taskkill", "/PID", str(self.proc.pid), "/T", "/F"], capture_output=True); self.proc.wait(); self.proc.stdout.close()
        time.sleep(.5); shutil.rmtree(self.dir, ignore_errors=True)

    def raw(self, path, body=None, headers=None):
        req = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", data=None if body is None else json.dumps(body).encode(), headers=headers or {})
        try:
            with urllib.request.urlopen(req, timeout=15) as r: return r.status, r.read(), r.headers
        except urllib.error.HTTPError as e:
            return e.code, e.read(), e.headers

    def get(self, path): return json.loads(self.raw(path)[1])
    def post(self, path, body): return json.loads(self.raw(path, body)[1])
    def act(self, action, target=""): return self.post("/api/action", {"action": action, "target": target})
    def add(self, *items): return self.post("/api/add", {"items": list(items)})

    def until(self, fn, sec=20):
        end, last = time.time() + sec, None
        while time.time() < end:
            try:
                last = fn()
                if last: return last
            except (OSError, ValueError) as e: last = e
            time.sleep(.15)
        raise AssertionError(f"délai dépassé, dernier résultat : {last!r}")

    def idle(self): return self.until(lambda: (lambda s: s if not s["job"] and not s["queue"] else None)(self.get("/api/state")), 25)
    def calls(self):
        f = self.data / "bin/calls.log"
        return f.read_text(encoding="utf-8-sig").split() if f.exists() else []


yt = lambda i: "https://www.youtube.com/watch?v=" + i


class Logic(unittest.TestCase):
    """Logique complète avec le faux yt-dlp."""
    @classmethod
    def setUpClass(cls): cls.a = App()
    @classmethod
    def tearDownClass(cls): cls.a.close()
    def setUp(self):
        self.a.act("queue_clear"); self.a.act("stop"); self.a.act("auth_retry")

    def analyze(self, t): return self.a.post("/api/analyze", {"text": t})

    def test_links_all_forms_deduplicated(self):
        i = "dQw4w9WgXcQ"
        r = self.analyze(f"""regarde https://youtu.be/{i}?si=abc, puis (https://www.youtube.com/watch?app=desktop&v={i}&t=10s)
            https://m.youtube.com/shorts/{i} https://music.youtube.com/watch?v={i}&feature=share https://www.youtube.com/embed/{i}
            https://youtube.com/live/abcdefghijkhttps://youtu.be/ABCDEFGHIJK "https://exemple.fr/page".""")
        self.assertEqual([v["id"] for v in r["videos"]], [i, "abcdefghijk", "ABCDEFGHIJK"])
        self.assertEqual(r["dups"], 4)
        self.assertEqual([o["url"] for o in r["others"]], ["https://exemple.fr/page"])

    def test_links_playlists(self):
        r = self.analyze("https://www.youtube.com/playlist?list=PLabc123 https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLxyz https://www.youtube.com/watch?v=abcdefghijk&list=RDabcdefghijk")
        self.assertEqual([(p["list"], p["video"]) for p in r["playlists"]], [("PLabc123", ""), ("PLxyz", "dQw4w9WgXcQ")])
        self.assertEqual(len(r["videos"]), 2)

    def test_many_links(self):
        t0 = time.time(); r = self.analyze("\n".join(yt(f"id{n:09d}") for n in range(600)) * 2)
        self.assertEqual(len(r["videos"]), 600); self.assertLess(time.time() - t0, 6)

    def test_same_video_never_reaches_ytdlp_twice(self):
        r = self.a.add({"url": yt("DUPLICATE01"), "type": "mp4"}, {"url": "https://youtu.be/DUPLICATE01?si=x", "type": "mp4"}, {"url": "https://www.youtube.com/shorts/DUPLICATE01", "type": "mp4"})
        self.assertEqual((r["added"], r["known"]), (1, 2))
        self.a.idle()
        r = self.a.add({"url": yt("DUPLICATE01"), "type": "mp4"})
        self.assertEqual((r["added"], r["have"]), (0, 1))
        self.a.idle(); self.assertEqual(self.a.calls().count(yt("DUPLICATE01")), 1)
        # Autre format : téléchargement légitime ; remplacement explicite aussi
        self.assertEqual(self.a.add({"url": yt("DUPLICATE01"), "type": "mp3"})["added"], 1)
        self.assertEqual(self.a.add({"url": yt("DUPLICATE01"), "type": "mp4", "force": 1})["added"], 1)
        self.a.idle(); self.assertEqual(self.a.calls().count(yt("DUPLICATE01")), 3)

    def test_ids_are_case_sensitive(self):
        self.assertEqual(self.a.add({"url": yt("CaSeCaSeCaS"), "type": "mp4"}, {"url": yt("casecasecas"), "type": "mp4"})["added"], 2)
        self.a.idle()

    def test_deleted_file_can_be_downloaded_again(self):
        self.a.add({"url": yt("GONEFILE001"), "type": "mp3"}); self.a.idle()
        next(self.a.mp3.glob("GONEFILE001*")).unlink()
        self.assertEqual(self.a.add({"url": yt("GONEFILE001"), "type": "mp3"})["added"], 1); self.a.idle()

    def test_playlist(self):
        r = self.a.get("/api/playlist?list=PLtest")
        self.assertEqual(r["title"], "Ma liste")
        self.assertEqual([(e["id"], e["title"], e["gone"]) for e in r["entries"]], [("AAAAAAAAAA1", "Un été", False), ("aaaaaaaaaa1", "Deux", False), ("GGGGGGGGGGG", "[Private video]", True)])
        self.assertIn("n'existe pas", self.a.get("/api/playlist?list=PLvide")["error"])

    def test_history_and_library(self):
        self.a.add({"url": yt("HISTORY0001"), "type": "mp4"}); self.a.idle()
        lib = self.a.get("/api/library"); f = next(x for x in lib["files"] if x["id"] == "HISTORY0001")
        self.assertEqual((f["title"], f["channel"], f["dur"]), ("Titre HISTORY0001 - é", "Chaîne", 12))
        self.a.act("favorite", ["HISTORY0001"]); self.assertTrue(next(x for x in self.a.get("/api/library")["files"] if x["id"] == "HISTORY0001")["fav"])
        self.a.act("history_remove", next(h["key"] for h in lib["history"] if h["id"] == "HISTORY0001"))
        self.assertFalse([h for h in self.a.get("/api/library")["history"] if h["id"] == "HISTORY0001"])

    def test_private_video_fails_once_with_reason(self):
        self.a.add({"url": yt("PRIVATEVID1"), "type": "mp4"}); s = self.a.idle()
        self.assertEqual([e["reason"] for e in s["errors"] if e["id"] == "PRIVATEVID1"], ["Vidéo privée."])
        self.assertEqual(self.a.calls().count(yt("PRIVATEVID1")), 1)
        self.a.act("delete_error", "*"); self.assertEqual(self.a.get("/api/state")["errors"], [])

    def test_bot_check_pauses_queue_instead_of_hammering(self):
        self.a.add({"url": yt("BOTBOTBOTB1"), "type": "mp4"}, {"url": yt("AFTERBOT001"), "type": "mp4"})
        s = self.a.until(lambda: (lambda s: s if s["auth"] else None)(self.a.get("/api/state")))
        time.sleep(3); s = self.a.get("/api/state")
        self.assertEqual(len(s["queue"]), 2); self.assertEqual(self.a.calls().count(yt("BOTBOTBOTB1")), 1); self.assertNotIn(yt("AFTERBOT001"), self.a.calls())

    def test_crash_resumes_and_positions_survive(self):
        self.a.add({"url": yt("POSITION001"), "type": "mp4"}); self.a.idle()
        f = next(x for x in self.a.get("/api/library")["files"] if x["id"] == "POSITION001")
        self.a.post("/api/position", {"path": f["path"], "t": 123.4, "d": 500})
        self.assertAlmostEqual(next(x for x in self.a.get("/api/library")["files"] if x["id"] == "POSITION001")["pos"], 123.4, 1)
        self.a.add({"url": yt("SLOWSLOWSL1"), "type": "mp4"}, {"url": yt("NEXTNEXTNE1"), "type": "mp3"})
        self.a.until(lambda: (self.a.get("/api/state")["job"] or {}).get("id") == "SLOWSLOWSL1"); time.sleep(2)
        self.a.kill(); self.a.start()
        s = self.a.until(lambda: (lambda s: s if s["job"] else None)(self.a.get("/api/state")))
        self.assertEqual(s["job"]["id"], "SLOWSLOWSL1"); self.assertEqual(s["queue"][0]["id"], "NEXTNEXTNE1")
        n = subprocess.run(["powershell", "-NoProfile", "-c", f"@(Get-Process yt-dlp -ea 0 | ? Path -like '{str(self.a.dir).replace(chr(39), chr(39) * 2)}*').Count"], capture_output=True, text=True).stdout.strip()
        self.assertEqual(n, "1", "l'ancien processus aurait dû être arrêté")
        self.assertAlmostEqual(next(x for x in self.a.get("/api/library")["files"] if x["id"] == "POSITION001")["pos"], 123.4, 1)
        self.a.act("stop"); self.a.idle()

    def test_settings_validation_and_startup(self):
        s = self.a.post("/api/savesettings", {"theme": "mist", "quality": "720", "pathMP4": "n'importe quoi", "autoClosePopup": 0, "startup": 1})
        self.assertEqual((s["theme"], s["quality"], s["autoClosePopup"], s["startup"]), ("mist", "720", 0, True)); self.assertTrue(s["pathMP4"].endswith("Vidéos d'été"))
        self.assertTrue((self.a.data / "run/YouDlp-Dashboard.lnk").exists())
        self.assertFalse(self.a.post("/api/savesettings", {"startup": 0})["startup"])

    def test_only_local_page_is_served(self):
        self.assertEqual(self.a.raw("/api/state", headers={"Host": "pirate.example"})[0], 403)
        self.assertEqual(self.a.raw("/api/action", {"action": "queue_clear"}, {"Origin": "https://pirate.example"})[0], 403)
        self.assertEqual(self.a.raw("/api/media?file=" + urllib.parse.quote(r"C:\Windows\win.ini"))[0], 404)
        secret = self.a.dir / "secret.mp4"; secret.write_bytes(b"x")
        for p in (str(secret), str(self.a.mp4) + r"\..\secret.mp4"): self.assertEqual(self.a.raw("/api/media?file=" + urllib.parse.quote(p))[0], 404)
        self.a.act("delete_file", [str(secret)]); self.assertTrue(secret.exists())
        out = subprocess.run(["netstat", "-ano", "-p", "TCP"], capture_output=True, text=True, errors="ignore").stdout
        self.assertIn(f"127.0.0.1:{self.a.port}", out); self.assertNotIn(f"0.0.0.0:{self.a.port}", out)

    def test_hostile_urls_are_refused(self):
        for u in ('https://x.fr/" & calc', "file:///C:/x", "https://x.fr/a|mp3", "", "--exec calc"): self.assertEqual(self.a.add({"url": u, "type": "mp4"})["bad"], 1, u)

    def test_media_ranges(self):
        blob = os.urandom(9_000_001); (self.a.mp4 / "Plage + été #1.mp4").write_bytes(blob)
        u = "/api/media?file=" + urllib.parse.quote(str(self.a.mp4 / "Plage + été #1.mp4"), safe="")
        self.assertEqual(self.a.raw(u)[1], blob)
        for r, want in (("bytes=0-", blob), ("bytes=8000000-", blob[8000000:]), ("bytes=5-9", blob[5:10]), ("bytes=-7", blob[-7:])):
            st, body, h = self.a.raw(u, headers={"Range": r}); self.assertEqual((st, body == want), (206, True), r)
        self.assertEqual(self.a.raw(u, headers={"Range": "bytes=9000001-"})[0], 416)

    def test_paused_player_does_not_freeze_app(self):
        (self.a.mp4 / "gros.mp4").write_bytes(bytes(60_000_000)); s = socket.create_connection(("127.0.0.1", self.a.port))
        s.sendall(f"GET /api/media?file={urllib.parse.quote(str(self.a.mp4 / 'gros.mp4'))} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".encode()); s.recv(1000)
        time.sleep(.5); t0 = time.time()
        for _ in range(10): self.a.get("/api/state")
        self.assertLess(time.time() - t0, 1.5); s.close()


class Real(unittest.TestCase):
    """Vrais yt-dlp et ffmpeg, sur un serveur local."""
    @classmethod
    def setUpClass(cls):
        cls.a = App(real=True); cls.src = cls.a.dir / "src"; cls.src.mkdir()
        for n in ("clip", "autre"):
            subprocess.run([ROOT / "bin/ffmpeg.exe", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=320x180:d=4", "-f", "lavfi", "-i", "sine=440:d=4", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", "-shortest", cls.src / f"{n}.mp4"], check=True)
        class H(http.server.SimpleHTTPRequestHandler):
            def log_message(self, *a): pass
        cls.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(H, directory=str(cls.src))); cls.url = f"http://127.0.0.1:{cls.srv.server_port}/"
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()
    @classmethod
    def tearDownClass(cls): cls.srv.shutdown(); cls.srv.server_close(); cls.a.close()

    def test_progress_is_smooth_and_covers_conversion(self):
        """Débit bridé avec une coupure au milieu : la barre avance toujours, ne recule jamais, et inclut la conversion."""
        src = self.src / "long.m4a"
        subprocess.run([ROOT / "bin/ffmpeg.exe", "-loglevel", "error", "-f", "lavfi", "-i", "anoisesrc=d=600:c=pink", "-c:a", "aac", "-b:a", "64k", src], check=True)
        data = src.read_bytes()
        class Slow(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a): pass
            def do_HEAD(self): self.head()
            def head(self): self.send_response(200); self.send_header("Content-Type", "audio/mp4"); self.send_header("Content-Length", str(len(data))); self.end_headers()
            def do_GET(self):
                if self.path == "/page":  # comme YouTube, la page annonce la durée
                    page = json.dumps({"@context": "https://schema.org", "@type": "VideoObject", "name": "Long", "duration": "PT600S", "contentUrl": f"http://{self.headers['Host']}/long.m4a"})
                    page = f'<html><head><title>Long</title><script type="application/ld+json">{page}</script></head></html>'.encode()
                    self.send_response(200); self.send_header("Content-Type", "text/html"); self.send_header("Content-Length", str(len(page))); self.end_headers(); self.wfile.write(page); return
                self.head(); n = len(data) // 40
                try:
                    for i in range(0, len(data), n):
                        self.wfile.write(data[i:i + n]); time.sleep(3 if i == n * 20 else .12)
                except OSError: pass
        srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Slow); threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.a.add({"url": f"http://127.0.0.1:{srv.server_port}/page", "type": "mp3", "quality": "192k"})
        seen, t0 = [], time.time()
        self.a.until(lambda: self.a.get("/api/state")["job"])
        while time.time() - t0 < 90:
            j = self.a.get("/api/state")["job"]
            if not j: break
            seen.append((round(time.time() - t0, 1), j["percent"], j["stage"], j["etaSec"])); time.sleep(.3)
        srv.shutdown(); srv.server_close()
        if os.environ.get("YOUDLP_TRACE"): print(*seen, sep="\n")
        pc = [x[1] for x in seen]; stages = {x[2] for x in seen}
        self.assertEqual(pc, sorted(pc), "la barre a reculé")
        self.assertLess(max(b - a for a, b in zip(pc, pc[1:])), 25, "saut trop brusque")
        self.assertIn("Conversion MP3", stages); self.assertTrue(any(x[3] > 0 for x in seen))
        self.assertGreater(pc[-1], 80); self.assertFalse(self.a.get("/api/state")["errors"])

    def test_locked_partial_file_is_not_fatal(self):
        """Syncthing ou un antivirus lit le gros fichier partiel : yt-dlp ne peut pas le renommer tout de suite."""
        a = App(real=True); held = []
        try:
            data = (self.src / "clip.mp4").read_bytes()
            class Slow(http.server.BaseHTTPRequestHandler):
                def log_message(self, *x): pass
                def do_HEAD(self): self.send_response(200); self.send_header("Content-Type", "video/mp4"); self.send_header("Content-Length", str(len(data))); self.end_headers()
                def do_GET(self):
                    self.do_HEAD(); n = len(data) // 10 + 1
                    try:
                        for i in range(0, len(data), n): self.wfile.write(data[i:i + n]); time.sleep(.3)
                    except OSError: pass
            srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Slow); threading.Thread(target=srv.serve_forever, daemon=True).start()
            a.add({"url": f"http://127.0.0.1:{srv.server_port}/gros.mp4", "type": "mp4"})
            part = a.until(lambda: next(a.data.glob("tmp/*.part"), None), 20)
            self.assertEqual(list(a.mp4.iterdir()), [], "le fichier partiel ne doit pas être dans le dossier final")
            held.append(open(part, "rb")); time.sleep(8)  # sans partage de suppression, comme Syncthing
            self.assertTrue(part.exists()); held.pop().close()
            s = a.idle(); self.assertEqual(s["errors"], [])
            self.assertEqual((a.mp4 / "gros.mp4").read_bytes(), data); self.assertEqual(list(a.data.glob("tmp/*")), [])
            srv.shutdown(); srv.server_close()
        finally:
            for f in held: f.close()
            a.close()

    def test_mp4_then_mp3(self):
        self.assertEqual(self.a.add({"url": self.url + "clip.mp4", "type": "mp4"}, {"url": self.url + "autre.mp4", "type": "mp3", "quality": "128k"})["added"], 2)
        s = self.a.idle(); self.assertEqual(s["errors"], [])
        self.assertEqual(next(self.a.mp4.glob("*.mp4")).name, "clip.mp4"); mp3 = next(self.a.mp3.glob("*.mp3"))
        info = subprocess.run([ROOT / "bin/ffmpeg.exe", "-i", mp3], capture_output=True, text=True, errors="ignore").stderr
        self.assertIn("128 kb/s", info); self.assertEqual({f["type"] for f in self.a.get("/api/library")["files"]}, {"mp4", "mp3"})


if __name__ == "__main__":
    unittest.main(verbosity=2)
