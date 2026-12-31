"""film_job.py <path> <size in bytes> <seconds>: film_look.look() for one file, as JSON.

Refuses a file that isn't the one Jellyfin described, before and after."""
import base64, json, os, stat, subprocess, sys
import film_look


def shape(path, index):
    """Width by height as shown. The file itself knows best how wide its dots are."""
    said = subprocess.run(["ffprobe", "-v", "error", "-of", "json", "-select_streams", str(index), "-show_entries",
                           "stream=width,height,sample_aspect_ratio", path], capture_output=True, text=True, timeout=60, check=True).stdout
    film = json.loads(said)["streams"][0]
    across, down = (int(v) for v in (film.get("sample_aspect_ratio") or "1:1").split(":"))
    return film["width"] / film["height"] * (across / down if across > 0 and down > 0 else 1)


def state(path, size):
    now = os.stat(path)
    if not stat.S_ISREG(now.st_mode) or now.st_size != size:
        sys.exit("this is not the file Jellyfin described")
    return now.st_ino, now.st_mtime_ns


path, size, seconds = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
if not path.startswith("/"):
    sys.exit("not a file")
before = state(path, size)
found = film_look.look(path, seconds, shape(path, film_look.stream(path)[0]))
if state(path, size) != before:
    sys.exit("the file changed meanwhile")
line = found["line"]
print(json.dumps({"line": line and base64.b64encode(line).decode(), "area": found["area"]}))
