"""python test.py, inside the image: the rules that matter most, with films and pictures made here."""
import base64, io, json, subprocess, tempfile, threading, urllib.error, urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from PIL import Image, ImageDraw
import film_look, looker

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


def picture(kind, size, draw):
    image = Image.new(kind, size)
    draw(ImageDraw.Draw(image))
    data = io.BytesIO()
    image.save(data, "PNG")
    return base64.b64encode(data.getvalue()).decode()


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

    whole = films["bars"].read_bytes()
    broken = folder / "broken.mkv"
    broken.write_bytes(whole[:len(whole) // 2])
    code, found = film(broken)
    assert code == 422 or found["area"] is None, "half of it can't be read"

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
