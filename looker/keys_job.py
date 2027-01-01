"""One pass over a film: the faces in its key pictures, and small pictures of it, 30 on a sheet.

Reads {"path", "size": bytes, "seconds", "area": part without black bars or null}, writes
{"faces": people.Faces, packed, "strip": {width, height, across, down, times}, "sheets": [WebP]}. Bytes are base64."""
import base64, heapq, io, json, queue, subprocess, sys, threading
import cv2
import numpy as np
from PIL import Image
import film_file, film_look, people

SMALL, EVERY, ACROSS, DOWN = 480, 10, 5, 6       # a small picture's width, seconds, and how many on a sheet
QUALITY = 60
LATE = 16                                        # pictures. ffmpeg gives those of many films a place or two too late


class Strip:
    """For every ten seconds the nearest picture, and never the same one twice. Only what a sheet needs is kept."""
    def __init__(self, height, seconds):
        self.height, self.last_place = height, int(seconds // EVERY)
        self.times, self.sheets, self.open, self.place, self.before = [], [], [], 0, None
        self.waiting = []

    def add(self, time, picture):
        """Each time only once. The times may be a little out of order."""
        heapq.heappush(self.waiting, (time, picture))
        if len(self.waiting) > LATE:
            self.next(*heapq.heappop(self.waiting))

    def next(self, time, picture):
        while self.place <= self.last_place and self.place * EVERY <= time:
            at, before = self.place * EVERY, self.before
            self.take(*(before if before and at - before[0] <= time - at else (time, picture)))
            self.place += 1
        self.before = time, picture

    def take(self, time, picture):
        if self.times and self.times[-1] == time:
            return
        self.times.append(time)
        self.open.append(picture)
        if len(self.open) == ACROSS * DOWN:
            self.close()

    def close(self):
        sheet = np.zeros((DOWN * self.height, ACROSS * SMALL, 3), np.uint8)
        for i, picture in enumerate(self.open):
            row, column = divmod(i, ACROSS)
            sheet[row * self.height:(row + 1) * self.height, column * SMALL:(column + 1) * SMALL] = picture
        data = io.BytesIO()
        Image.fromarray(sheet[:, :, ::-1]).save(data, "WEBP", quality=QUALITY, method=4)
        self.sheets.append(data.getvalue())
        self.open = []

    def finish(self):
        while self.waiting:
            self.next(*heapq.heappop(self.waiting))
        if self.before and self.place <= self.last_place:
            self.take(*self.before)
        if self.open:
            self.close()
        return dict(width=SMALL, height=self.height, across=ACROSS, down=DOWN, times=[round(t, 1) for t in self.times])


def in_order(times, rows, lines):
    """The pictures by their time, and the faces with them."""
    order = np.argsort(times, kind="stable")
    place = np.empty(len(order), int)
    place[order] = np.arange(len(order))
    rows = rows.copy()
    rows[:, people.PICTURE] = place[rows[:, people.PICTURE].astype(int)]
    faces = np.argsort(rows[:, people.PICTURE], kind="stable")
    return np.asarray(times)[order], rows[faces], lines[faces]


def even(value):
    return max(2, round(value / 2) * 2)


def look(path, seconds, area):
    index, hdr = film_look.stream(path)
    film = film_file.about(path, index)
    if film["vision"] == 5:
        sys.exit("Dolby Vision without a picture in ordinary colours")
    left, top = round(area[0] * film["width"] / 2) * 2, round(area[1] * film["height"] / 2) * 2
    width = even((area[0] + area[2]) * film["width"] - left)
    height = even((area[1] + area[3]) * film["height"] - top)
    high = even(people.WIDE * height / (width * film["wide"]))
    low = even(SMALL * film["height"] / (film["width"] * film["wide"]))

    def sized(across, down):
        if hdr:      # the same steps as for the colours of a film, and as in the app's player
            return film_look.HDR.replace(f"w={film_look.WIDE}:h=-2", f"w={across}:h={down}").replace("rgb24", "bgr24")
        # Without a note in the file, HD has the colours of HD. ffmpeg would take those of old television.
        guess = ":in_color_matrix=bt709" if film["colours"] in (None, "unknown") and film["width"] >= 1280 else ""
        return f"scale={across}:{down}:flags=area{guess},format=bgr24"

    graph = (f"split[a][b];[a]crop={width}:{height}:{left}:{top},{sized(people.WIDE, high)}[large];"
             f"[b]{sized(SMALL, low)},pad={people.WIDE}:{low}[small];[large][small]vstack,showinfo=checksum=0")
    ffmpeg = subprocess.Popen(
        ["ffmpeg", "-nostdin", "-hide_banner", "-nostats", "-loglevel", "info", "-noautorotate", "-threads", "2",
         "-skip_frame", "nokey", "-i", path, "-map", f"0:{index}", "-an", "-sn", "-vf", graph, "-fps_mode", "passthrough",
         "-pix_fmt", "bgr24", "-f", "rawvideo", "-"], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    said = queue.Queue()

    def listen():
        for line in ffmpeg.stderr:
            if b"pts_time:" in line:
                said.put(float(line.split(b"pts_time:")[1].split()[0]))

    threading.Thread(target=listen, daemon=True).start()
    size, seen, times, rows, lines, strip = (high + low) * people.WIDE * 3, set(), [], [], [], Strip(low, seconds)
    while len(data := ffmpeg.stdout.read(size)) == size:
        time = max(0.0, said.get(timeout=30))
        if time in seen:
            continue
        seen.add(time)
        both = np.frombuffer(data, np.uint8).reshape(high + low, people.WIDE, 3)
        row, line = people.find(both[:high], number=len(times))
        rows.append(row)
        lines.append(line)
        times.append(time)
        strip.add(time, both[high:, :SMALL].copy())
    if ffmpeg.wait() or not times or max(times) < seconds * 0.95 - 60:
        sys.exit("not all of it could be read")
    times, rows, lines = in_order(times, np.concatenate(rows), np.concatenate(lines))
    part = np.array([left / film["width"], top / film["height"], width / film["width"], height / film["height"]])
    faces = people.Faces(times=times, end=np.float64(seconds), rows=rows, numbers=lines.astype(np.float16), area=part, high=np.int64(high))
    return faces, strip.finish(), strip.sheets


if __name__ == "__main__":
    cv2.setNumThreads(2)
    asked = json.load(sys.stdin)
    with film_file.Same(asked["path"], asked["size"]):
        faces, strip, sheets = look(asked["path"], asked["seconds"], asked.get("area") or [0, 0, 1, 1])
    print(json.dumps({"faces": base64.b64encode(faces.pack()).decode(), "strip": strip,
                      "sheets": [base64.b64encode(sheet).decode() for sheet in sheets]}))
