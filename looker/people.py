"""Who is in a picture: faces as 128 numbers each, and names for them from the portraits of a film's cast.

Faces that belong together have similar numbers. They come from SFace (Apache 2.0, runs on OpenCV), faces from YuNet.
Nobody is named from one portrait alone: the faces of the whole film are put into groups first, and a group is compared
with the cast. The groups without a name are kept as well: they are people, too, and take their own faces.

find(picture)         -> rows and numbers of the faces in a picture that is WIDE dots wide
portrait(data)        -> the numbers of a portrait, or None when there is no face in it
Faces                 what one pass over a film finds
learn(faces, cast)    -> Known, and who is in which picture
Known.names(numbers)  -> names for faces of one picture, which may be a new one
look(data, known)     -> who is in a picture somebody is looking at right now
"""
import io
import cv2
import numpy as np
from PIL import Image, ImageOps
from looks import rounded
from models import HERE

WIDE = 960                      # a film's picture without its bars, when faces are looked for
SMALLEST = 32, 40               # a face, across and down
TOGETHER, NAMED = 0.45, 0.48    # how similar groups are that become one, and a group and a portrait
FACE, AHEAD = 0.42, 0.05        # a single face and its group, and how far ahead of the next one
MOST = 6000                     # faces that are grouped. All of them get a name
# Where eyes, nose and mouth lie in the 112 x 112 dots SFace was trained with.
TEMPLATE = np.array([[38.2946, 51.6963], [73.5318, 51.5014], [56.0252, 71.7366], [41.5493, 92.3655], [70.7299, 92.2041]])
PICTURE, LEFT, TOP, ACROSS, DOWN, SURE, SHARP, TURNED = range(8)     # columns of a row
reader, finders = None, {}


def upright(picture, points):
    """The face inside five points, turned and sized so that they lie on the template (Umeyama)."""
    points = np.asarray(points, np.float64).reshape(5, 2)
    a, b = points.mean(0), TEMPLATE.mean(0)
    x, y = points - a, TEMPLATE - b
    u, s, v = np.linalg.svd(y.T @ x / 5)
    flip = np.array([1, np.sign(np.linalg.det(u @ v))])
    turn = u @ np.diag(flip) @ v * ((s * flip).sum() / x.var(0).sum())
    return cv2.warpAffine(picture, np.hstack([turn, (b - turn @ a)[:, None]]), (112, 112), flags=cv2.INTER_LINEAR)


def numbers(face):
    global reader
    if reader is None:
        reader = cv2.FaceRecognizerSF.create(HERE + "sface.onnx", "")
    return unit(reader.feature(face).ravel())


def unit(v):
    return v / np.linalg.norm(v, axis=-1, keepdims=True)


def found(picture, least):
    size = picture.shape[1], picture.shape[0]
    if size not in finders:
        if len(finders) > 4:
            finders.clear()
        finders[size] = cv2.FaceDetectorYN.create(HERE + "yunet.onnx", "", size, least, 0.3, 200)
    finders[size].setScoreThreshold(least)
    faces = finders[size].detect(picture)[1]
    return [] if faces is None else list(faces)


def find(picture, number=0, most=200, may_go_on=lambda: True):
    """Rows and numbers, the largest face first. May stop in the middle; then it is None."""
    rows, lines = [], []
    faces = [f for f in found(picture, 0.7) if f[2] >= SMALLEST[0] and f[3] >= SMALLEST[1]]
    for face in sorted(faces, key=lambda f: -f[2] * f[3])[:most]:
        if not may_go_on():
            return None
        eyes_and_mouth = face[4:14].reshape(5, 2)
        dots = upright(picture, eyes_and_mouth)
        sharp = cv2.Laplacian(cv2.cvtColor(dots, cv2.COLOR_BGR2GRAY), cv2.CV_64F).var()
        left, right, nose = eyes_and_mouth[:3]
        between = right - left
        turned = abs((nose - (left + right) / 2) @ between) / (between @ between + 1e-6)      # 0: from the front
        rows.append([number, *face[:4], face[14], sharp, turned])
        lines.append(numbers(dots))
    return np.array(rows, np.float32).reshape(-1, 8), np.array(lines, np.float32).reshape(-1, 128)


def opened(data, formats=("JPEG", "PNG", "WEBP")):
    image = ImageOps.exif_transpose(Image.open(io.BytesIO(data), formats=formats))
    return cv2.cvtColor(np.asarray(image.convert("RGB")), cv2.COLOR_RGB2BGR)


def portrait(data):
    dots = opened(data)
    scale = 480 / max(dots.shape[:2])
    small = cv2.resize(dots, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA if scale < 1 else cv2.INTER_LINEAR)
    faces = found(small, 0.6)
    if not faces:
        return None
    face = upright(dots, max(faces, key=lambda f: f[2] * f[3])[4:14] / scale)
    return unit(numbers(face) + numbers(face[:, ::-1])).astype(np.float32)


class Packed:
    """Numbers as bytes. Whoever keeps them for us doesn't have to know what is in them."""
    fields = ()

    def __init__(self, **values):
        self.__dict__.update(values)

    def pack(self):
        data = io.BytesIO()
        np.savez(data, **{name: getattr(self, name) for name in self.fields})
        return data.getvalue()

    @classmethod
    def unpack(cls, data):
        with np.load(io.BytesIO(data), allow_pickle=False) as values:
            return cls(**{name: values[name] for name in cls.fields})


class Faces(Packed):
    """times: of every picture that was looked at. area: the part of it, 0 to 1. high: of that part, WIDE dots across."""
    fields = "times", "end", "rows", "numbers", "area", "high"

    @classmethod
    def unpack(cls, data):
        faces = super().unpack(data)
        faces.numbers = unit(faces.numbers.astype(np.float32))       # kept with half the digits
        return faces


class Known(Packed):
    """What a film knows about its people: one line of numbers for each, first those with a name, in the order of ids."""
    fields = "ids", "numbers", "area", "high"

    def names(self, lines, pictures):
        """For every face the place of its name in ids, or -1. A name only once in a picture."""
        names = np.full(len(lines), -1)
        if not len(lines) or not len(self.ids):
            return names
        alike, every = lines @ self.numbers.T, np.arange(len(lines))
        who = alike.argmax(1)
        best = alike[every, who].copy()
        alike[every, who] = -9
        sure = (best >= FACE) & (best - alike.max(1) >= AHEAD) & (who < len(self.ids))
        names[sure] = who[sure]
        for picture in np.unique(pictures):
            here = np.where(pictures == picture)[0]
            for name in set(names[here].tolist()) - {-1}:
                same = here[names[here] == name]
                names[same[best[same] < best[same].max()]] = -1
        return names


def clear(rows):
    """How good a face is to go by: large, sharp, from the front, surely a face."""
    return (np.minimum(rows[:, DOWN], 160) / 160 * (0.3 + 0.7 * np.minimum(rows[:, SHARP], 300) / 300)
            * np.maximum(0.15, 1 - 1.6 * rows[:, TURNED]) * rows[:, SURE])


def groups(lines, pictures, stop=TOGETHER):
    """Joins the two most similar groups until none are similar enough. Two faces in one picture are never one person."""
    count = len(lines)
    alike = lines @ lines.T
    np.fill_diagonal(alike, -9)
    apart = pictures[:, None] == pictures[None]
    np.fill_diagonal(apart, False)
    size, own, alive = np.ones(count), [[i] for i in range(count)], np.ones(count, bool)
    open_to = alike.copy()
    open_to[apart] = -9
    best = open_to.argmax(1)
    value = open_to[np.arange(count), best]
    while True:
        i = int(value.argmax())
        if value[i] < stop:
            break
        j = int(best[i])
        never = apart[i] | apart[j]
        # The average over all pairs, kept up to date (Lance and Williams).
        row = (size[i] * alike[i] + size[j] * alike[j]) / (size[i] + size[j])
        row[i] = row[j] = -9
        alike[i] = alike[:, i] = row
        size[i] += size[j]
        apart[i] = apart[:, i] = never
        own[i] += own[j]
        own[j], alive[j] = [], False
        now = row.copy()
        now[never | ~alive] = -9
        open_to[i] = open_to[:, i] = now
        open_to[j] = open_to[:, j] = alike[j] = alike[:, j] = value[j] = -9
        best[i] = now.argmax()
        value[i] = now[best[i]]
        again = np.where(alive & ((best == i) | (best == j)))[0]
        again = again[again != i]
        if len(again):
            best[again] = open_to[again].argmax(1)
            value[again] = open_to[again, best[again]]
        closer = alive & (now > value)
        closer[i] = False
        best[closer], value[closer] = i, now[closer]
    return [np.array(sorted(group)) for group in own if group]


def learn(faces, cast):
    """cast: {id: numbers of the portrait}. -> Known, and for every face the place of its name in Known.ids, or -1."""
    ids, lines, pictures = list(cast), faces.numbers, faces.rows[:, PICTURE].astype(int)
    known = Known(ids=np.array([], "U64"), numbers=np.zeros((0, 128), np.float32), area=faces.area, high=faces.high)
    if not ids or not len(lines):
        return known, np.full(len(lines), -1)
    portraits, good = np.array([cast[i] for i in ids], np.float32), clear(faces.rows)
    some = np.arange(len(lines)) if len(lines) <= MOST else np.sort(np.argsort(-good)[:MOST])

    found = []
    for group in groups(lines[some], pictures[some]):
        group = some[group]
        best = np.array(sorted(group, key=lambda i: -good[i])[:8])
        middle = unit((lines[best] * (good[best] / good[best].sum())[:, None]).sum(0))
        alike = portraits @ middle
        first = int(alike.argmax())
        ahead = alike[first] - np.delete(alike, first).max() if len(alike) > 1 else 9
        found.append((float(alike[first]), ahead, first, group, middle))

    # The surest group comes first. A second one may have the same name, unless both are in one picture.
    named, rest, seen = {}, [], {}
    for likeness, ahead, who, group, middle in sorted(found, key=lambda g: -g[0]):
        here = set(pictures[group].tolist())
        if likeness >= NAMED and ahead >= AHEAD and not here & seen.get(who, set()):
            seen.setdefault(who, set()).update(here)
            named.setdefault(who, []).extend(group.tolist())
        else:
            rest.append((group, middle))

    # How somebody looks in this film: their clearest faces, and a little of the portrait.
    people = []
    for who in sorted(named):
        best = sorted(named[who], key=lambda i: -good[i])[:12]
        middle = unit(lines[best].mean(0))
        near = [i for i in best if lines[i] @ middle >= 0.5] or best
        people.append(unit(lines[near].mean(0) + 0.3 * portraits[who]))
    if not people:
        return known, np.full(len(lines), -1)
    others = [middle for group, middle in rest if len(group) >= 3 and (np.array(people) @ middle).max() < TOGETHER]
    known.ids, known.numbers = np.array([ids[who] for who in sorted(named)]), np.array(people + others, np.float32)
    return known, known.names(lines, pictures)


def spans(times, end, pictures, longest=12, gap=8):
    """Seconds from, to. A picture stands for the time until the next one that was looked at; short gaps are closed."""
    until, out = np.append(times[1:], end), []
    for picture in sorted(set(pictures)):
        start = float(times[picture])
        stop = max(start, min(float(until[picture]), start + longest))
        if out and start - out[-1][1] <= gap:
            out[-1][1] = stop
        else:
            out.append([start, stop])
    return [[round(start, 1), round(stop, 1)] for start, stop in out]


def look(data, known, may_go_on=lambda: True, longest=1280):
    """data: a JPEG of the whole picture, bars and all. None when it took too long."""
    picture = opened(data, formats=("JPEG",))
    high, wide = picture.shape[:2]
    if max(high, wide) > longest:
        raise ValueError("too large")
    left, top, across, down = (float(v) for v in known.area)
    x, y = round(left * wide), round(top * high)
    part = picture[y:max(y + 1, round((top + down) * high)), x:max(x + 1, round((left + across) * wide))]
    size = WIDE, int(known.high)
    faces = find(cv2.resize(part, size, interpolation=cv2.INTER_AREA if part.shape[1] >= WIDE else cv2.INTER_LINEAR), may_go_on=may_go_on)
    if faces is None:
        return None
    rows, lines = faces
    names, out = known.names(lines, rows[:, PICTURE]), []
    for row, name in zip(rows, names):
        if name < 0:
            continue
        x0, y0 = max(0, row[LEFT] / size[0]), max(0, row[TOP] / size[1])
        x1, y1 = min(1, (row[LEFT] + row[ACROSS]) / size[0]), min(1, (row[TOP] + row[DOWN]) / size[1])
        out.append({"id": str(known.ids[name]),
                    "box": rounded((left + x0 * across, top + y0 * down, (x1 - x0) * across, (y1 - y0) * down))})
    return {"people": out, "unnamed": int((names < 0).sum())}
