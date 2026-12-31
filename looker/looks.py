"""What the server keeps for the pictures of a film, a show or a season.

Every picture goes through ready() first, also before a model looks at it: turned the right way up, in sRGB.

This is the calculation the app did itself until 31 December 2026, function by function. Pillow and numpy only.
Boxes are [x, y, width, height], 0 to 1 from the upper left corner.

poster(image, faces, lines)              -> {colours, corner}
backdrop(image, faces, standing_out)     -> {focus, top}
logo(image)                              -> {part, style}
wall(backdrop, logo or None, shape)      -> {shade, style}   shape: of the film's stored picture, width by height
"""
import base64, io
import numpy as np
from PIL import Image, ImageCms, ImageOps

PAGE = (1320, 1620)              # the shape of a page
CORNERS = ("lowerRight", "upperRight", "lowerLeft", "upperLeft")   # the first one wins a draw


def short(value):
    """Four decimals, a half goes up, always from 0 to 1."""
    return min(1.0, max(0.0, float(np.floor(float(value) * 10_000 + 0.5) / 10_000)))


def rounded(box):
    """Left, top, width, height, and never beyond the edge once it is rounded."""
    x, y = short(box[0]), short(box[1])
    return [x, y, min(short(box[2]), round(1 - x, 4)), min(short(box[3]), round(1 - y, 4))]


def ready(image):
    image = ImageOps.exif_transpose(image)
    profile = image.info.get("icc_profile")
    mode = "RGBA" if image.mode in ("RGBA", "LA", "PA") or "transparency" in image.info else "RGB"
    if profile and image.mode in ("RGB", "RGBA", "CMYK"):
        try:
            image = ImageCms.profileToProfile(
                image, ImageCms.ImageCmsProfile(io.BytesIO(profile)), ImageCms.createProfile("sRGB"), outputMode=mode)
        except ImageCms.PyCMSError:
            pass                                     # a broken profile counts as none
    image = image.convert(mode)
    image.info.pop("icc_profile", None)
    return image


def filled(image, width, height, focus=0.5):
    """Fills a shape without stretching; what sticks out at the sides is cut off around `focus`."""
    scale = max(width / image.width, height / image.height)
    w, h = image.width * scale, image.height * scale
    left = -min(0.0, max(width - w, width / 2 - w * focus))
    top = (h - height) / 2
    return image.resize((width, height), Image.LANCZOS, box=(
        max(0, left / scale), max(0, top / scale), min(image.width, (left + width) / scale), min(image.height, (top + height) / scale)))


def flat(image):
    """Transparent things lie on black, as they do in the app."""
    if image.mode in ("RGBA", "LA", "PA") or "transparency" in image.info:
        image = image.convert("RGBA")
        return Image.alpha_composite(Image.new("RGBA", image.size, (0, 0, 0, 255)), image).convert("RGB")
    return image.convert("RGB")


# ---- Posters

def poster(image, faces, lines):
    image = flat(image)
    return dict(colours=colours(image), corner=corner(image, faces, lines))


def colours(image):
    dots = np.asarray(filled(image, 400, 594)).astype(np.int64)
    out = []
    for row in range(6):
        for column in range(4):
            part = dots[row * 594 // 6:(row + 1) * 594 // 6, column * 100:(column + 1) * 100].reshape(-1, 3)
            out += [(int(s) + len(part) // 2) // len(part) for s in part.sum(0)]
    return base64.b64encode(bytes(out)).decode()


MARK, INSET, PRINTED = 0.36, (0.21, 0.20), 0.891


def corner_box(name):
    right, low, aspect = name.endswith("Right"), name.startswith("lower"), 1.5
    middle = (1 - INSET[0] if right else INSET[0], aspect - INSET[1] if low else INSET[1])
    size = MARK * 0.92 / PRINTED
    return [(middle[0] - 0.5) / PRINTED + 0.5 - size / 2, (middle[1] / aspect - 0.5) / PRINTED + 0.5 - size / aspect / 2,
            size, size / aspect]


def overlap(a, b):
    across = min(a[0] + a[2], b[0] + b[2]) - max(a[0], b[0])
    down = min(a[1] + a[3], b[1] + b[3]) - max(a[1], b[1])
    smaller = min(a[2] * a[3], b[2] * b[3])
    return across * down / smaller if across > 0 and down > 0 and smaller > 0 else 0.0


def unrest(grey, box):
    height, width = grey.shape
    y0, y1 = max(0, int(box[1] * height)), min(height - 1, int((box[1] + box[3]) * height))
    x0, x1 = max(0, int(box[0] * width)), min(width - 1, int((box[0] + box[2]) * width))
    here = grey[y0:y1, x0:x1]
    across, down = grey[y0:y1, x0 + 1:x1 + 1] - here, grey[y0 + 1:y1 + 1, x0:x1] - here
    return float(np.sqrt(across ** 2 + down ** 2).sum() / max(1, here.size) / 255)


def corner(image, faces, lines):
    grey = np.asarray(image.convert("L").resize((100, 150), Image.LANCZOS)).astype(np.float64)
    titles = [w for w in lines if w[3] > 0.018 and w[2] > 0.12]

    def harm(name):
        box = corner_box(name)
        covered = lambda boxes: max((overlap(box, b) for b in boxes), default=0)
        habit = {"lowerRight": 0.20, "upperRight": 0.04}.get(name, 0)
        return (min(1.2, covered(titles) * 2.5) + min(1, covered(faces) * 1.6) + min(0.7, unrest(grey, box) * 5) - habit)
    return min(CORNERS, key=harm)


# ---- Wide pictures

def backdrop(image, faces, standing_out=None):
    """standing_out: middle of what stands out, 0 to 1 across, for a picture without a large face."""
    image = flat(image)
    middle = focus(image, faces)
    if middle is None:
        middle = 0.5 if standing_out is None else standing_out
    return dict(focus=short(middle), top=short(top(image, middle)))


SHARP_TO = 0.62          # further down than this the picture melts into the page


def focus(image, faces):
    found = []
    for x, y, w, h in faces:
        if h <= 0.12:
            continue                                 # faces in a crowd
        size = w * max(0.0, min(y + h, SHARP_TO) - y)
        if size > 0:
            found.append((x, x + w, size))
    if not found:
        return None
    found.sort(key=lambda f: f[0])
    share = min(1.0, PAGE[0] / PAGE[1] * image.height / image.width)
    largest = max(found, key=lambda f: f[2])
    best = (largest[2], (largest[0] + largest[1]) / 2)
    for first in range(len(found)):
        for last in range(first, len(found)):
            group = found[first:last + 1]
            end = max(f[1] for f in group)
            if end - group[0][0] > share:
                break
            size = sum(f[2] for f in group)
            if size > best[0]:
                best = (size, (group[0][0] + end) / 2)
    return min(max(best[1], min(0.5, share / 2)), max(0.5, 1 - share / 2))


def top(image, middle):
    # Never larger than the picture is.
    scale = min(1.0, image.height / PAGE[1])
    width, height = max(1, int(min(PAGE[0] * scale, image.width))), max(1, int(PAGE[1] * scale))
    rows = max(1, min(height, width * 4 // 25))
    dots = np.asarray(filled(image, width, height, middle))[:rows:4, ::4].astype(np.float64)
    return float((dots @ np.array([0.30, 0.59, 0.11])).mean() / 255)


# ---- Logos

def premultiplied(image, width, height):
    dots = np.asarray(image.convert("RGBA")).astype(np.float64)
    dots[..., :3] *= dots[..., 3:] / 255
    small = [np.asarray(Image.fromarray(dots[..., c].astype(np.float32), "F").resize((width, height), Image.LANCZOS))
             for c in range(4)]
    return np.clip(np.round(np.stack(small, -1)), 0, 255)


def logo_part(image):
    width = min(200, image.width)
    small = premultiplied(image, width, max(1, image.height * width // image.width))
    there = small[..., 3] > 24
    if not there.any():
        return [0.0, 0.0, 1.0, 1.0], small
    rows, columns = np.where(there.any(1))[0], np.where(there.any(0))[0]
    h, w = there.shape
    return [columns[0] / w, rows[0] / h, (columns[-1] - columns[0] + 1) / w, (rows[-1] - rows[0] + 1) / h], small


def logo(image):
    part, small = logo_part(image)
    solid = small[..., 3].sum()
    bright = float((small[..., :3] @ np.array([0.30, 0.59, 0.11])).sum() / solid) if solid > 0 else 1
    style = "white" if bright < 0.05 else "glowing" if bright < 0.34 else "plain"
    return dict(part=rounded(part), style=style)


def trimmed(image):
    x, y, w, h = logo_part(image)[0]
    left, upper = int(np.floor(x * image.width)), int(np.floor(y * image.height))
    return image.crop((left, upper, min(image.width, int(np.ceil((x + w) * image.width))),
                       min(image.height, int(np.ceil((y + h) * image.height)))))


# ---- The logo on the film's own picture, out of focus

def brightness(rgb):
    return (np.clip(rgb, 0, 255) / 255) ** 2.2 @ np.array([0.2126, 0.7152, 0.0722])


def contrast(a, b):
    return (np.maximum(a, b) + 0.05) / (np.minimum(a, b) + 0.05)


def linear(v):
    v = np.clip(v, 0, 1)
    return np.where(v <= 0.04045, v / 12.92, ((v + 0.055) / 1.055) ** 2.4)


def encoded(v):
    v = np.clip(v, 0, 1)
    return np.where(v <= 0.0031308, v * 12.92, 1.055 * v ** (1 / 2.4) - 0.055)


def oklab(rgb):
    lms = np.cbrt(linear(rgb) @ np.array([[0.4122214708, 0.2119034982, 0.0883024619], [0.5363325363, 0.6806995451, 0.2817188376],
                                [0.0514459929, 0.1073969566, 0.6299787005]]))
    return lms @ np.array([[0.2104542553, 1.9779984951, 0.0259040371], [0.793617785, -2.428592205, 0.7827717662],
                           [-0.0040720468, 0.4505937099, -0.808675766]])


def blurred(dots, sigma):
    """What is beyond an edge is like the edge."""
    reach = int(sigma * 4)
    weights = np.exp(-np.arange(-reach, reach + 1) ** 2 / (2 * sigma ** 2))
    weights /= weights.sum()
    for axis in (0, 1):
        room = [(reach, reach) if a == axis else (0, 0) for a in range(3)]
        dots = np.apply_along_axis(np.convolve, axis, np.pad(dots, room, "edge"), weights, "valid")
    return dots


def wall(image, sign=None, shape=16 / 9):
    height = max(1, round(1024 / shape))
    page = filled(flat(image), 1024, height)
    # Out of focus as the app draws it: 34 dots on 1024, in linear light, and a little more colour.
    small = linear(np.asarray(page.resize((256, max(1, round(height / 4))), Image.BOX)).astype(np.float64) / 255)
    dots = blurred(small, 8.5)
    grey = (dots @ np.array([0.2126, 0.7152, 0.0722]))[..., None]
    dots = encoded(grey + (dots - grey) * 1.25) * 255
    rows = max(4, int(32 * height / 1024))
    dots = np.stack([np.asarray(Image.fromarray(dots[..., c].astype(np.float32), "F").resize((32, rows), Image.LANCZOS))
                     for c in range(3)], -1)
    behind = np.sort(brightness(dots[rows // 4:max(rows // 4 + 1, rows - rows // 4), 32 // 5:32 - 32 // 5].reshape(-1, 3)))
    bright = behind[min(len(behind) - 1, len(behind) * 4 // 5)]
    part = 0.16 / bright if bright > 0.16 else 1.0
    return dict(shade=short(part ** (1 / 2.2)),
                style=None if sign is None else wall_style(trimmed(sign), float(behind.mean() * part)))


def wall_style(sign, light):
    dots = premultiplied(sign, 80, max(1, sign.height * 80 // max(1, sign.width))).reshape(-1, 4)
    part = dots[:, 3] / 255
    printed, there = part.sum(), part > 0.3
    if not there.any():
        return "plain"
    part, rgb = part[there], np.minimum(1, dots[there, :3] / 255 / part[there, None])
    solid, own = part.sum(), brightness(rgb * 255)
    mean, lost = float((own * part).sum() / solid), float(part[contrast(own, light) < 1.6].sum())
    if not (mean < light or contrast(mean, light) < 3.2 or lost / solid > 0.3):
        return "plain"
    place = oklab(rgb)
    middle = (place * part[:, None]).sum(0) / solid
    spread = max(0.0, ((place ** 2).sum(1) * part).sum() / solid - (middle ** 2).sum()) ** 0.5
    # One colour becomes white. Of several nothing but a white shape would be left, so they get light behind them.
    return "white" if spread < 0.13 - 0.09 * printed / max(1, len(dots)) else "glowing"
