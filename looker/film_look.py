"""The colours of a film from beginning to end, and which part of its picture isn't black bars.

look(address, length, shape) -> {"line": 768 bytes or None, "area": [left, top, width, height] or None}

address: the film's file. length: seconds. shape: width by height of the picture as it is SHOWN, with pixels that
aren't square already stretched. None means: not known, and nobody is told anything.

Cutting off a piece of the picture is the worst that can happen here. So `area` is only ever smaller than everything
when every single place that was asked for could be read. It needs ffmpeg with zscale (checked at the start) and numpy.
"""
import hashlib, json, math, subprocess, sys
import numpy as np
from looks import rounded

PICTURES, COLUMNS = 64, 4
WIDE = 480                     # enough to tell 1.85, 2.00 and 2.39 apart
EVERY = 15                     # seconds, once there seem to be bars. The app looked every 30
RATIOS = (4 / 3, 1.66, 1.78, 1.85, 2.00, 2.20, 2.35, 2.39, 2.40)
# HDR has to look on the line as it does on the screen: the same steps in the same order as in the app's player.
HDR = (f"zscale=w={WIDE}:h=-2:t=linear:npl=100:f=bilinear,tonemap=tonemap=hable:desat=0,"
       "zscale=p=bt709:t=bt709:m=bt709:r=tv,format=rgb24")
SDR = f"scale={WIDE}:-2:flags=area,format=rgb24"


class Unreadable(Exception):
    pass


class Interrupted(Exception):
    """Somebody watches something. Go on later."""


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
    # Only a picture that can be shown by itself is unpacked. Not turned: `area` is about what is stored.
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


def grey(picture):
    """As eyes see it. Weights on the plain numbers would take a dark blue night for black."""
    return ((picture / 255.0) ** 2.2 @ np.array([0.2126, 0.7152, 0.0722])) ** (1 / 2.2) * 255


def evidence(picture):
    """('defines' | 'lit' | None, (left, top, right, bottom)). Only a bright picture says where the edge is."""
    dots = grey(picture)
    height, width = dots.shape
    lit = dots > round(0.08 * 255)
    rows = np.where(lit.sum(1) > int(width * 0.02))[0]
    if not len(rows):
        return None, None
    upper, lower = rows[0], rows[-1]
    part = lit[upper:lower + 1]
    columns = np.where(part.sum(0) > int(len(part) * 0.02))[0]
    scattered = not len(columns)
    if scattered:
        columns = np.where(part.any(0))[0]
    box = (columns[0] / width, upper / height, (columns[-1] + 1) / width, (lower + 1) / height)
    bright = dots[upper:lower + 1, columns[0]:columns[-1] + 1].mean() / 255 >= 0.06
    large = box[2] - box[0] >= 0.3 and box[3] - box[1] >= 0.3
    return ("defines" if bright and large and not scattered else "lit"), box


class Bars:
    def __init__(self):
        self.defining, self.box = set(), None

    def add(self, picture):
        kind, box = evidence(picture)
        if kind is None:
            return
        if kind == "defines":
            # The same picture found from many places is still one.
            self.defining.add(hashlib.sha1(picture.tobytes()).digest())
        self.box = box if self.box is None else (
            min(self.box[0], box[0]), min(self.box[1], box[1]), max(self.box[2], box[2]), max(self.box[3], box[3]))

    @property
    def is_whole(self):
        return self.box is not None and self.box[0] <= 0.005 and self.box[1] <= 0.005 \
            and self.box[2] >= 0.995 and self.box[3] >= 0.995

    def area(self, shape):
        """None unless at least five different bright pictures say so."""
        if self.is_whole:
            return [0, 0, 1, 1]
        if len(self.defining) < 5:
            return None
        left, upper, right, lower = self.box
        width, height = right - left, lower - upper
        measured = width * shape / height
        ratio = min(RATIOS, key=lambda r: abs(r / measured - 1))
        if abs(ratio / measured - 1) <= 0.02:
            if height >= 0.995 and width < 0.995:
                new = (left + width / 2 - ratio / shape * height / 2, upper, ratio / shape * height, height)
            else:
                new = (left, upper + height / 2 - width * shape / ratio / 2, width, width * shape / ratio)
            x, y = max(0, new[0]), max(0, new[1])
            new = (x, y, min(1, new[0] + new[2]) - x, min(1, new[1] + new[3]) - y)
            if width - new[2] <= 0.005 and height - new[3] <= 0.005:
                left, upper, width, height = new
        return rounded((left, upper, width, height))


def places(length):
    """Everywhere the app itself would have looked (twelve places all over the film, every 30 seconds), and between."""
    twelve = [length * (0.1 + 0.8 * k / 11) for k in range(12)]
    return sorted(set(twelve + [t for t in np.arange(EVERY, length - 5, EVERY).tolist()]))


def look(address, length, shape, may_go_on=lambda: True):
    """may_go_on is asked before every picture. Say no while somebody watches, and Interrupted comes."""
    if not (math.isfinite(length) and length > 0 and math.isfinite(shape) and shape > 0):
        raise Unreadable("no length or no shape")

    def take(time):
        for _ in range(2):
            if not may_go_on():
                raise Interrupted
            picture = still(address, time, film)
            if picture is not None:
                bars.add(picture)
                return picture
        return None

    if not may_go_on():
        raise Interrupted
    film, bars = stream(address), Bars()
    line = [None if p is None else stripes(p) for p in
            (take((number + 0.5) / PICTURES * length) for number in range(PICTURES))]
    known = [i for i, stripe in enumerate(line) if stripe]
    data = None
    if len(known) >= PICTURES - 4:
        # A few that can't be read look like the nearest one: the line is an ornament.
        data = bytes(v for i in range(PICTURES) for v in line[min(known, key=lambda k: abs(k - i))])
    if bars.is_whole:
        return dict(line=data, area=[0, 0, 1, 1])
    isComplete = len(known) == PICTURES
    for time in places(length):
        if not isComplete or bars.is_whole:
            break
        isComplete = take(time) is not None
    if bars.is_whole:
        return dict(line=data, area=[0, 0, 1, 1])
    return dict(line=data, area=bars.area(shape) if isComplete else None)


def tag(data):
    return hashlib.sha256(data).hexdigest()[:16]


if __name__ == "__main__":
    found = look(sys.argv[1], float(sys.argv[2]), float(sys.argv[3]))
    print(found["line"] and tag(found["line"]), found["area"])
