"""Looks at pictures and films for NocturneServer. One thing at a time; it keeps nothing and knows no keys.

GET  /          {"maker": ..., "can": [parts]}
POST /pictures  {"want": [parts], "shape": width by height, "middle": of who stands out or null, "poster"|"backdrop"|"logo": base64}
                -> {"found": {part: fields}, "failed": {part: why}}
POST /film      {"path": ..., "size": bytes, "seconds": length} -> {"line": base64 or null, "area": [...] or null}
POST /go-on     without one every few seconds, the film is dropped: the server may be gone, or somebody watches
POST /stop      drops the film now

503: not now (busy, or too little memory). 409: dropped. 422: this one can't be done.
"""
import base64, io, json, os, signal, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from PIL import Image
import film_look, looks, models

MAKER, CAN = "looks 2", ["poster", "backdrop", "logo", "wall", "film"]
PATIENCE = 8                    # seconds without a go-on
LONGEST = 45 * 60               # for one film
ROOM = {"pictures": 1.0, "film": 2.0, "running": 0.7}      # GB that have to be free
one_at_a_time, go_on = threading.Lock(), [0.0]


class NotNow(Exception): code = 503
class Dropped(Exception): code = 409
class Cannot(Exception): code = 422


def free():
    with open("/proc/meminfo") as lines:
        return next(int(line.split()[1]) for line in lines if line.startswith("MemAvailable")) / 1e6


def pictures(asked):
    def opened(name):
        if name not in asked:
            return None
        return looks.ready(Image.open(io.BytesIO(base64.b64decode(asked[name])), formats=("JPEG", "PNG", "WEBP", "GIF", "BMP")))

    def poster():
        image = opened("poster")
        return looks.poster(image, models.faces(image), models.lines(image))

    def backdrop():
        image = opened("backdrop")
        return looks.backdrop(image, models.faces(image), asked.get("middle"))

    make = {"poster": poster, "backdrop": backdrop,
            "logo": lambda: looks.logo(opened("logo")),
            "wall": lambda: looks.wall(opened("backdrop"), opened("logo"), asked["shape"])}
    found, failed = {}, {}
    for part in asked["want"]:
        try:
            found[part] = make[part]()
        except Exception as error:       # one bad picture says nothing about the others
            failed[part] = f"{type(error).__name__}: {error}"[:200]
    return {"found": found, "failed": failed}


def film(asked):
    """In a process group of its own, so that everything can be stopped at once, in the middle of a picture as well."""
    go_on[0] = began = time.monotonic()
    job = subprocess.Popen([sys.executable, "film_job.py", asked["path"], str(asked["size"]), str(asked["seconds"])],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
    said = {}
    reader = threading.Thread(target=lambda: said.update(zip(("out", "error"), job.communicate())), daemon=True)
    reader.start()
    try:
        while reader.is_alive():
            reader.join(0.2)
            if time.monotonic() - go_on[0] > PATIENCE:
                raise Dropped("nobody said go on")
            if free() < ROOM["running"]:
                raise NotNow("too little memory")
            if time.monotonic() - began > LONGEST:
                raise Cannot("takes too long")
    finally:
        try:
            os.killpg(job.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        reader.join()
    if job.returncode:
        raise Cannot(said["error"].decode(errors="replace").strip().splitlines()[-1][-200:] if said["error"] else "failed")
    return json.loads(said["out"])


class Answers(BaseHTTPRequestHandler):
    def do_GET(self):
        self.answer(200, {"maker": MAKER, "can": CAN})

    def do_POST(self):
        asked = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.path in ("/go-on", "/stop"):
            go_on[0] = time.monotonic() if self.path == "/go-on" else 0.0
            return self.answer(200, {})
        work = {"/pictures": pictures, "/film": film}.get(self.path)
        if work is None:
            return self.answer(404, {"error": "no such thing"})
        if not one_at_a_time.acquire(blocking=False):
            return self.answer(503, {"error": "busy"})
        try:
            if free() < ROOM[self.path[1:]]:
                raise NotNow("too little memory")
            code, said = 200, work(json.loads(asked))
        except (NotNow, Dropped, Cannot) as error:
            code, said = error.code, {"error": str(error)}
        except Exception as error:
            code, said = 422, {"error": f"{type(error).__name__}: {error}"[:200]}
        finally:
            one_at_a_time.release()
        self.answer(code, said)

    def answer(self, code, said):
        body = json.dumps(said).encode()
        try:
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, *_):
        pass


if __name__ == "__main__":
    film_look.check()
    os.nice(15)
    subprocess.run(["ionice", "-c", "3", "-p", str(os.getpid())], check=False)
    signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
    ThreadingHTTPServer(("0.0.0.0", 3243), Answers).serve_forever()
