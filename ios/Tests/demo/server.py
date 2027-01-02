"""A generated provider for the screen tests: invented channels, programmes and films, pictures drawn by ffmpeg.

usage: server.py <folder of generated clips> [port]. Listens on 127.0.0.1 only. Nothing here comes from a real provider."""
import base64, json, os, re, subprocess, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

CLIPS = sys.argv[1]
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8899
GROUPS = {
    "General": ["Aurora One", "Meridian", "Canal Lumen", "Northside", "Atlas", "Harbour 6", "Solstice"],
    "Sports": ["Arena", "Arena 2", "Velocity", "Court Side", "Peloton"],
    "Films": ["Nocturne", "Reel Classic", "Silver Screen", "Matinee"],
    "Kids": ["Pebble", "Tiny Planet", "Kite"],
    "Music": ["Octave", "Vinyl", "Night Drive"],
}
SHOWS = ["Morning Edition", "The Long Coast", "City After Dark", "Open Kitchen", "Evening News", "Line of Sight",
         "Wild Latitudes", "The Quiet Hour", "Second Half", "Studio Nine", "Letters from the North", "Midnight Express"]
CHANNELS = [(1000 + i, name, str(g + 1)) for i, (g, name) in
            enumerate((g, n) for g, names in enumerate(GROUPS.values()) for n in names)]
MOVIES = ["Glass Harbour", "Orbit", "The Violet Hour", "Saltwater", "Northern Line", "Paper Lanterns", "Eclipse Road", "Halcyon"]
VIEWERS = []
SERIES = ["Undertow", "The Archivist", "Cold Signal", "Lowlands"]


def b64(t):
    return base64.b64encode(t.encode()).decode()


def programmes(sid):
    """Half-hour to ninety-minute programmes from yesterday to tomorrow, the same for every request."""
    t = (int(time.time()) // 86400 - 1) * 86400 + (sid % 3) * 600
    end, i, out = t + 3 * 86400, sid, []
    while t < end:
        length = [1800, 3600, 2700, 5400][(i * 7 + sid) % 4]
        out.append({"id": str(i), "title": b64(SHOWS[(i * 5 + sid) % len(SHOWS)]),
                    "description": b64("Generated for the screen tests."),
                    "start_timestamp": str(t), "stop_timestamp": str(t + length), "has_archive": 0})
        t, i = t + length, i + 1
    return out


def answer(q):
    action = q.get("action", [""])[0]
    sid = int(q.get("stream_id", ["0"])[0] or 0)
    if action == "get_live_streams":
        return [{"stream_id": i, "num": n + 1, "name": name, "category_id": cat, "stream_icon": "",
                 "tv_archive": 1 if n < 4 else 0, "tv_archive_duration": 2 if n < 4 else 0}
                for n, (i, name, cat) in enumerate(CHANNELS)]
    if action in ("get_live_categories", "get_vod_categories", "get_series_categories"):
        names = list(GROUPS) if "live" in action else ["Drama", "Adventure"]
        return [{"category_id": str(i + 1), "category_name": n} for i, n in enumerate(names)]
    if action == "get_vod_streams":
        return [{"stream_id": 5000 + i, "name": n, "category_id": str(i % 2 + 1), "stream_icon": f"http://127.0.0.1:{PORT}/poster/{i}.jpg",
                 "container_extension": "mp4", "added": "1700000000"} for i, n in enumerate(MOVIES)]
    if action == "get_series":
        return [{"series_id": 7000 + i, "name": n, "category_id": str(i % 2 + 1), "cover": f"http://127.0.0.1:{PORT}/poster/{i + 3}.jpg"}
                for i, n in enumerate(SERIES)]
    if action == "get_series_info":
        return {"episodes": {"1": [{"id": str(9000 + e), "episode_num": e, "season": 1, "title": f"Chapter {e}",
                                    "container_extension": "mp4", "info": {}} for e in range(1, 7)]}}
    if action == "get_simple_data_table":
        return {"epg_listings": programmes(sid)}
    if action == "get_short_epg":
        now = time.time()
        return {"epg_listings": [p for p in programmes(sid) if int(p["stop_timestamp"]) > now][:3]}
    now = time.time()
    return {"user_info": {"auth": 1, "status": "Active"},
            "server_info": {"timestamp_now": int(now), "time_now": time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(now)), "timezone": "UTC"}}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def body(self, data, kind):
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def file(self, path, kind):
        size = os.path.getsize(path)
        m = re.match(r"bytes=(\d+)-(\d*)$", self.headers.get("Range", ""))
        a = int(m[1]) if m else 0
        b = min(int(m[2]) if m and m[2] else size - 1, size - 1)
        self.send_response(206 if m else 200)
        self.send_header("Content-Type", kind)
        self.send_header("Accept-Ranges", "bytes")
        if m:
            self.send_header("Content-Range", f"bytes {a}-{b}/{size}")
        self.send_header("Content-Length", str(b - a + 1))
        self.end_headers()
        with open(path, "rb") as f:
            f.seek(a)
            left = b - a + 1
            while left > 0:
                chunk = f.read(min(65536, left))
                if not chunk:
                    break
                self.wfile.write(chunk)
                left -= len(chunk)

    def do_GET(self):
        u = urlsplit(self.path)
        last = u.path.rsplit("/", 1)[-1]
        number = re.match(r"\d+", last)
        try:
            if u.path == "/player_api.php":
                return self.body(json.dumps(answer(parse_qs(u.query))).encode(), "application/json")
            if u.path.startswith("/poster/") and number:
                return self.file(os.path.join(CLIPS, f"poster{int(number[0]) % 8}.jpg"), "image/jpeg")
            if u.path.startswith(("/movie/", "/series/")):
                return self.file(os.path.join(CLIPS, "film.mp4"), "video/mp4")
            if number and not last.endswith(".m3u8"):
                return self.live(int(number[0]))
            self.send_error(404)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def live(self, sid):
        """The clip in a loop at its own speed, like a broadcast."""
        while len(VIEWERS) >= 3:      # a player never needs more; anything beyond is a leak
            VIEWERS.pop(0).kill()
        p = subprocess.Popen(["ffmpeg", "-v", "quiet", "-re", "-stream_loop", "-1", "-i", os.path.join(CLIPS, f"live{sid % 6}.ts"),
                              "-c", "copy", "-f", "mpegts", "-"], stdout=subprocess.PIPE, stdin=subprocess.DEVNULL)
        VIEWERS.append(p)
        print(time.strftime("%H:%M:%S"), "live", sid, "viewers", len(VIEWERS), flush=True)
        try:
            self.send_response(200)
            self.send_header("Content-Type", "video/mp2t")
            self.end_headers()
            while chunk := p.stdout.read1(65536):
                self.wfile.write(chunk)
        finally:
            p.kill()
            p.wait()
            if p in VIEWERS:
                VIEWERS.remove(p)


ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
