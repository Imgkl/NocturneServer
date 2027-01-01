"""Looks at pictures and films for NocturneServer. One thing at a time; it keeps nothing and knows no keys.
What it has to remember, the server keeps for it and sends along again. Bytes are base64.

GET  /          {"maker": ..., "can": [parts]}
POST /pictures  {"want": [parts], "shape": width by height, "middle": of who stands out or null, "poster"|"backdrop"|"logo": base64}
                -> {"found": {part: fields}, "failed": {part: why}}
POST /film      {"path": ..., "size": bytes, "seconds": length} -> {"line": base64 or null, "area": [...] or null}
POST /keys      {"path", "size", "seconds", "area"} -> the faces of a film and small pictures of it, see keys_job.py
POST /people    {"faces", "cast"} -> who they are, see people_job.py
POST /go-on     without one every few seconds, the film is dropped: the server may be gone, or somebody watches
POST /stop      drops the film now
POST /look      {"picture": JPEG, "known": from /people} -> {"people": [{"id", "box"}], "unnamed": count}
                Who is in this very picture. It doesn't wait for anything above: somebody has stopped a film and is waiting.

503: not now (busy, or too little memory). 409: dropped. 422: this one can't be done.
"""
import base64, io, json, os, signal, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import numpy as np
from PIL import Image
import film_look, looks, models, people

MAKER, CAN = "looks 3", ["poster", "backdrop", "logo", "wall", "film", "keys", "people"]
PATIENCE = 8                    # seconds without a go-on
LONGEST = 45 * 60               # for one film
AT_ONCE = 2.8                   # seconds to say who is in a picture
ROOM = {"pictures": 1.0, "film": 2.0, "keys": 2.0, "people": 2.0, "look": 0.3, "running": 0.7}      # GB that have to be free
LATER = "nice", "-n", "15", "ionice", "-c", "3"
one_at_a_time, looking, go_on = threading.Lock(), threading.Lock(), [0.0]


class NotNow(Exception): code = 503
class Dropped(Exception): code = 409
class Cannot(Exception): code = 422


def free():
    with open("/proc/meminfo") as lines:
        return next(int(line.split()[1]) for line in lines if line.startswith("MemAvailable")) / 1e6


def pictures(asked):
    os.nice(15)                          # only this thread, and every request has one of its own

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


def job(script, asked):
    """In a process group of its own, so that everything can be stopped at once, in the middle of a picture as well."""
    go_on[0] = began = time.monotonic()
    job = subprocess.Popen([*LATER, sys.executable, script], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, start_new_session=True)
    said = {}
    reader = threading.Thread(target=lambda: said.update(zip(("out", "error"), job.communicate(asked))), daemon=True)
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


def look(asked):
    until = time.monotonic() + AT_ONCE
    found = people.look(base64.b64decode(asked["picture"]), people.Known.unpack(base64.b64decode(asked["known"])),
                        may_go_on=lambda: time.monotonic() < until)
    if found is None:
        raise NotNow("took too long")
    return found


# How each is done, and what may only be done one at a time.
WORK = {"/pictures": (lambda asked: pictures(json.loads(asked)), one_at_a_time),
        "/film": (lambda asked: job("film_job.py", asked), one_at_a_time),
        "/keys": (lambda asked: job("keys_job.py", asked), one_at_a_time),
        "/people": (lambda asked: job("people_job.py", asked), one_at_a_time),
        "/look": (lambda asked: look(json.loads(asked)), looking)}


class Answers(BaseHTTPRequestHandler):
    def do_GET(self):
        self.answer(200, {"maker": MAKER, "can": CAN})

    def do_POST(self):
        asked = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.path in ("/go-on", "/stop"):
            go_on[0] = time.monotonic() if self.path == "/go-on" else 0.0
            return self.answer(200, {})
        if self.path not in WORK:
            return self.answer(404, {"error": "no such thing"})
        work, turn = WORK[self.path]
        if not turn.acquire(blocking=False):
            return self.answer(503, {"error": "busy"})
        try:
            if free() < ROOM[self.path[1:]]:
                raise NotNow("too little memory")
            code, said = 200, work(asked)
        except (NotNow, Dropped, Cannot) as error:
            code, said = error.code, {"error": str(error)}
        except Exception as error:
            code, said = 422, {"error": f"{type(error).__name__}: {error}"[:200]}
        finally:
            turn.release()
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
    # Read from the disk now, not when somebody waits for it.
    people.find(np.zeros((540, people.WIDE, 3), np.uint8))
    people.numbers(np.zeros((112, 112, 3), np.uint8))
    signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
    ThreadingHTTPServer(("0.0.0.0", 3243), Answers).serve_forever()
