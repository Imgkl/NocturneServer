"""The colours of a film from beginning to end: 768 bytes, or None when too much of it can't be read.

It needs ffmpeg with zscale (checked at the start) and numpy.
"""
import json, math, subprocess
import numpy as np

PICTURES, COLUMNS = 64, 4
WIDE = 480
# HDR has to look on the line as it does on the screen: the same steps in the same order as in the app's player.
HDR = (f"zscale=w={WIDE}:h=-2:t=linear:npl=100:f=bilinear,tonemap=tonemap=hable:desat=0,"
       "zscale=p=bt709:t=bt709:m=bt709:r=tv,format=rgb24")
SDR = f"scale={WIDE}:-2:flags=area,format=rgb24"


class Unreadable(Exception):
    pass


def check():
    said = subprocess.run(["ffmpeg", "-hide_banner", "-filters"], capture_output=True, text=True).stdout
    missing = [f for f in ("zscale", "tonemap", "scale") if f" {f} " not in said]
    if missing:
        raise RuntimeError(f"this ffmpeg has no {', '.join(missing)}")


def stream(address):
    """Which stream is the film, and whether it is HDR. A cover inside the file is a video stream, too."""
    done = subprocess.run(["ffprobe", "-v", "error", "-of", "json", "-show_entries",
                           "stream=index,width,height,color_transfer:stream_disposition=attached_pic,default",
                           "-select_streams", "v", address], capture_output=True, text=True, timeout=60)
    try:
        found = json.loads(done.stdout)["streams"]
    except (ValueError, KeyError):
        raise Unreadable(done.stderr[-200:])
    found = [s for s in found if s.get("width") and not s["disposition"].get("attached_pic")]
    if not found:
        raise Unreadable("no film in it")
    film = max(found, key=lambda s: (s["disposition"].get("default", 0), s["width"] * s["height"], -s["index"]))
    return film["index"], film.get("color_transfer") in ("smpte2084", "arib-std-b67")


def still(address, time, film):
    """The nearest whole picture before `time`, small, as it is stored: height, width, 3. None if there is none."""
    index, hdr = film
    # Only a picture that can be shown by itself is unpacked.
    try:
        done = subprocess.run(
            ["nice", "-n", "15", "ffmpeg", "-v", "error", "-nostdin", "-noautorotate", "-threads", "2", "-skip_frame",
             "nokey", "-noaccurate_seek", "-ss", f"{time:.3f}", "-i", address, "-map", f"0:{index}", "-frames:v", "1",
             "-vf", HDR if hdr else SDR, "-f", "image2pipe", "-c:v", "ppm", "-"], capture_output=True, timeout=60)
    except subprocess.TimeoutExpired:
        return None
    if done.returncode or not done.stdout.startswith(b"P6"):
        return None
    kind, size, most, dots = done.stdout.split(b"\n", 3)
    width, height = map(int, size.split())
    if len(dots) != width * height * 3:
        return None
    return np.frombuffer(dots, np.uint8).reshape(height, width, 3)


def stripes(picture):
    width = picture.shape[1]
    return [int(v) for c in range(COLUMNS)
            for v in picture[:, c * width // COLUMNS:(c + 1) * width // COLUMNS].reshape(-1, 3).mean(0)]


def look(address, length):
    if not (math.isfinite(length) and length > 0):
        raise Unreadable("no length")
    film = stream(address)

    def take(time):
        picture = still(address, time, film)
        return still(address, time, film) if picture is None else picture

    line = [None if p is None else stripes(p) for p in (take((number + 0.5) / PICTURES * length) for number in range(PICTURES))]
    known = [i for i, stripe in enumerate(line) if stripe]
    if len(known) < PICTURES - 4:
        return None
    # A few that can't be read look like the nearest one: the line is an ornament.
    return bytes(v for i in range(PICTURES) for v in line[min(known, key=lambda k: abs(k - i))])
