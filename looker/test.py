"""python test.py, inside the image: the rules that matter most, with films and pictures made here."""
import base64, io, json, subprocess, tempfile, threading, urllib.error, urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw
import film_look, keys_job, looker, people

SECONDS = 60
BARS = "drawbox=0:0:iw:35:black:fill,drawbox=0:ih-35:iw:35:black:fill"
DARK = "16+(lum(X,Y)-16)/40"
FILMS = {
    "bars": BARS,
    "none": "null",
    # Open for a few seconds only, like a film that is taller in a few scenes.
    "once": BARS.replace(":fill", ":fill:enable='not(between(t,30,36))'"),
    "dark all over": f"geq=lum='{DARK}':cb=128:cr=128,{BARS}",
    "dark edges": f"geq=lum='if(lt(Y,35)+gt(Y,234),{DARK},lum(X,Y))':cb='cb(X,Y)':cr='cr(X,Y)'",
}


def make(folder, name, change):
    path = folder / f"{name}.mkv"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", f"testsrc2=s=480x270:r=1:d={SECONDS}", "-vf", change,
                    "-g", "1", "-c:v", "libx264", "-preset", "ultrafast", "-qp", "14", str(path)], check=True)
    return path


def ask(where, body):
    request = urllib.request.Request(f"http://127.0.0.1:{port}{where}", json.dumps(body).encode())
    try:
        with urllib.request.urlopen(request, timeout=120) as answer:
            return answer.status, json.load(answer)
    except urllib.error.HTTPError as error:
        return error.code, json.load(error)


def film(path, more=0):
    return ask("/film", {"path": str(path), "size": path.stat().st_size + more, "seconds": SECONDS})


def picture(kind, size, draw, form="PNG"):
    image = Image.new(kind, size)
    draw(ImageDraw.Draw(image))
    data = io.BytesIO()
    image.save(data, form)
    return base64.b64encode(data.getvalue()).decode()


def text(data):
    return base64.b64encode(data).decode()


def invented(seed=1):
    """A film with three people, each with numbers of their own. The third is in no cast, and the first two meet."""
    dice = np.random.default_rng(seed)
    looks = people.unit(dice.normal(size=(4, 128)))
    who = np.array([0, 1] * 20 + [2] * 20)
    pictures = np.array([i // 2 for i in range(40)] + list(range(20, 40)))
    lines = people.unit(looks[who] + dice.normal(size=(60, 128)) * 0.05).astype(np.float32)
    rows = np.zeros((60, 8), np.float32)
    rows[:, people.PICTURE], rows[:, people.DOWN], rows[:, people.SURE], rows[:, people.SHARP] = pictures, 200, 0.9, 400
    times = np.arange(40) * 5.0 + np.where(np.arange(40) >= 10, 60, 0)        # nothing was looked at for a minute
    faces = people.Faces(times=times, end=np.float64(270), rows=rows, numbers=lines.astype(np.float16), area=np.array([0, 0.1, 1, 0.8]), high=np.int64(432))
    return faces, [people.unit(look + dice.normal(size=128) * 0.06).astype(np.float32) for look in looks]


looker.ROOM = dict.fromkeys(looker.ROOM, 0)
server = looker.ThreadingHTTPServer(("127.0.0.1", 0), looker.Answers)
port = server.server_address[1]
threading.Thread(target=server.serve_forever, daemon=True).start()

with tempfile.TemporaryDirectory() as folder:
    folder = Path(folder)
    with ThreadPoolExecutor(2) as pool:
        films = dict(zip(FILMS, pool.map(lambda film: make(folder, *film), FILMS.items())))

    looker.PATIENCE = 0.5
    assert film(films["none"]) == (409, {"error": "nobody said go on"})
    looker.PATIENCE = 600
    assert film(films["none"], more=1)[0] == 422, "another file than the one asked for"

    code, found = film(films["none"])
    assert code == 200 and len(base64.b64decode(found["line"])) == 768, found
    with ThreadPoolExecutor(3) as pool:
        areas = dict(zip(films, pool.map(lambda path: film_look.look(str(path), SECONDS, 480 / 270)["area"], films.values())))
    print(areas)
    left, top, width, height = areas["bars"]
    assert (left, width) == (0, 1) and abs(top - 35 / 270) < 0.005 and abs(height - 200 / 270) < 0.01
    assert areas["none"] == areas["once"] == areas["dark edges"] == [0, 0, 1, 1], "a piece would be cut off"
    assert areas["dark all over"] is None, "that was a guess"

    code, found = ask("/keys", {"path": str(films["bars"]), "size": films["bars"].stat().st_size, "seconds": SECONDS, "area": areas["bars"]})
    strip = found["strip"]
    assert code == 200 and strip == {"width": 480, "height": 270, "across": 5, "down": 6, "times": [0, 10, 20, 30, 40, 50, 59]}, strip
    sheet = np.asarray(Image.open(io.BytesIO(base64.b64decode(found["sheets"][0]))))
    assert len(found["sheets"]) == 1 and sheet.shape == (6 * 270, 5 * 480, 3)
    assert sheet[40:230, 10:470].mean() > 60 and sheet[:30, :480].max() < 12, "with its bars"
    assert sheet[270 + 40:270 + 230, 490:950].mean() > 60 and sheet[270:, 970:].max() == 0, "seven pictures, then nothing"
    faces = people.Faces.unpack(base64.b64decode(found["faces"]))
    assert len(faces.times) == SECONDS and not len(faces.rows) and abs(int(faces.high) - 960 * 200 / 480) <= 4, faces.high
    assert ask("/keys", {"path": str(films["bars"]), "size": 5, "seconds": SECONDS})[0] == 422, "another file than the one asked for"

    whole = films["bars"].read_bytes()
    broken = folder / "broken.mkv"
    broken.write_bytes(whole[:len(whole) // 2])
    code, found = film(broken)
    assert code == 422 or found["area"] is None, "half of it can't be read"
    assert ask("/keys", {"path": str(broken), "size": broken.stat().st_size, "seconds": SECONDS * 10})[0] == 422, "most of it is missing"

# Many films give their pictures a little out of order. None may be lost, and each keeps its time and its faces.
times, late = np.arange(100) * 7.0, np.arange(100)
late[1::2], late[::2] = np.arange(0, 100, 2), np.arange(1, 100, 2)
strips = [keys_job.Strip(20, 693), keys_job.Strip(20, 693)]
for strip, order in zip(strips, (range(100), late)):
    for i in order:
        strip.add(times[i], np.full((20, 480, 3), i * 2, np.uint8))
lists = [strip.finish() for strip in strips]
assert lists[0] == lists[1] and strips[0].sheets == strips[1].sheets and len(lists[0]["times"]) == 70, lists
rows = np.zeros((50, 8), np.float32)
rows[:, people.PICTURE] = np.repeat(np.arange(0, 100, 4), 2)        # two faces in every fourth picture that came
sorted_times, sorted_rows, lines = keys_job.in_order(times[late], rows, np.arange(50))
assert (sorted_times == times).all() and (np.diff(sorted_rows[:, people.PICTURE]) >= 0).all()
assert (sorted_times[sorted_rows[:, people.PICTURE].astype(int)] == times[late][rows[lines, people.PICTURE].astype(int)]).all()
assert (lines[::2] + 1 == lines[1::2]).all(), "the larger face stays first"

faces, portraits = invented()
nobody = picture("RGB", (300, 400), lambda draw: draw.rectangle((0, 0, 300, 200), fill=(90, 90, 200)), "JPEG")
cast = [{"id": name, "numbers": text(portrait.tobytes())} for name, portrait in zip(("second", "first", "never there"), (portraits[1], portraits[0], portraits[3]))]
code, found = ask("/people", {"faces": text(faces.pack()), "cast": cast + [{"id": "no face", "picture": nobody}, {"id": "broken", "picture": "AAAA"}]})
assert code == 200 and found["numbers"] == {"no face": None, "broken": None}, found
# A picture counts until the next one, 12 seconds at most.
assert found["seen"] == {"first": [[0, 57], [110, 160]], "second": [[0, 57], [110, 160]], "never there": []}, found["seen"]
known = people.Known.unpack(base64.b64decode(found["known"]))
assert sorted(known.ids.tolist()) == ["first", "second"] and len(known.numbers) == 3, "somebody without a name is somebody, too"
again, _ = invented()
both = people.unit(again.numbers[:3].astype(np.float32))                      # first, second, and the first once more
assert [known.ids[n] if n >= 0 else None for n in known.names(both, np.zeros(3))].count("first") == 1, "nobody is there twice"
assert (known.names(people.unit(again.numbers[40:].astype(np.float32)), np.arange(20)) == -1).all(), "a stranger got a name"
assert people.learn(faces, {})[0].names(both, np.zeros(3)).tolist() == [-1, -1, -1], "a film without a cast"

still = picture("RGB", (1280, 720), lambda draw: draw.ellipse((300, 100, 800, 700), fill=(200, 160, 140)), "JPEG")
assert ask("/look", {"picture": still, "known": found["known"]}) == (200, {"people": [], "unnamed": 0})
large = picture("RGB", (1400, 720), lambda draw: None, "JPEG")
cut = text(base64.b64decode(still)[:3000])
for bad in (large, cut, picture("RGB", (64, 64), lambda draw: None), "AAAA"):
    assert ask("/look", {"picture": bad, "known": found["known"]})[0] == 422
looker.AT_ONCE = -1
held = looker.people.found
looker.people.found = lambda *_: [np.array([100, 100, 90, 120] + [110, 130, 160, 130, 135, 160, 115, 190, 155, 190] + [0.9], np.float32)]
assert ask("/look", {"picture": still, "known": found["known"]})[0] == 503, "it has to give up"
looker.AT_ONCE = 2.8
code, said = ask("/look", {"picture": still, "known": found["known"]})
assert code == 200 and said == {"people": [], "unnamed": 1}, said
looker.people.found = held

poster = picture("RGB", (400, 600), lambda draw: draw.rectangle((0, 300, 400, 600), fill=(200, 40, 40)))
wide = picture("RGB", (1600, 900), lambda draw: draw.rectangle((0, 0, 1600, 200), fill=(230, 230, 230)))
logo = picture("RGBA", (900, 300), lambda draw: draw.rectangle((90, 60, 809, 239), fill=(0, 0, 0, 255)))
code, said = ask("/pictures", {"want": ["poster", "backdrop", "logo", "wall"], "shape": 16 / 9, "middle": 0.25,
                               "poster": poster, "backdrop": wide, "logo": logo})
found = said["found"]
assert code == 200 and not said["failed"], said
assert len(base64.b64decode(found["poster"]["colours"])) == 72
assert abs(found["logo"]["part"][0] - 0.1) < 0.02 and found["logo"]["style"] == "white", found["logo"]
assert abs(found["backdrop"]["focus"] - 0.25) < 0.01 and found["backdrop"]["top"] > 0.5, found["backdrop"]
code, said = ask("/pictures", {"want": ["logo", "poster"], "shape": 1.7, "logo": "AAAA", "poster": poster})
assert code == 200 and list(said["found"]) == ["poster"] and list(said["failed"]) == ["logo"], said
print("all as it should be")
