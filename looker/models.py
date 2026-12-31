"""Where faces and where writing are in a picture: boxes [x, y, width, height], 0 to 1 from the upper left corner.

Faces: YuNet (MIT). Writing: the detection part of PP-OCRv5 mobile (Apache 2.0); nothing is read. Both run on OpenCV."""
import os
import cv2
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__)) + "/models/"
cv2.setNumThreads(1)


def bgr(image):
    return cv2.cvtColor(np.asarray(image.convert("RGB")), cv2.COLOR_RGB2BGR)


# YuNet's faces reach from the hair to the chin. The app was made with flatter ones, and its numbers belong to those:
# width, height, and how far down the middle lies, compared on 586 faces.
WIDTH, HEIGHT, LOWER = 0.98, 0.745, 0.03


def faces(image, longest=1024, least=0.6):
    dots = bgr(image)
    scale = min(longest / max(dots.shape[:2]), 2)
    width, height = round(dots.shape[1] * scale), round(dots.shape[0] * scale)
    finder = cv2.FaceDetectorYN.create(HERE + "yunet.onnx", "", (width, height), least, 0.3, 200)
    found = finder.detect(cv2.resize(dots, (width, height), interpolation=cv2.INTER_AREA if scale < 1 else cv2.INTER_CUBIC))[1]
    out = []
    for x, y, w, h in (found if found is not None else np.zeros((0, 4)))[:, :4]:
        across, down, half, tall = x + w / 2, y + h * (0.5 + LOWER), w * WIDTH / 2, h * HEIGHT / 2
        x0, y0 = max(0, (across - half) / width), max(0, (down - tall) / height)
        x1, y1 = min(1, (across + half) / width), min(1, (down + tall) / height)
        out.append([float(x0), float(y0), float(x1 - x0), float(y1 - y0)])
    return out


text = None


def lines(image, longest=640, there=0.3, sure=0.6, grown=1.5):
    global text
    if text is None:
        text = cv2.dnn.readNetFromONNX(HERE + "text.onnx")
    dots = bgr(image)
    scale = longest / max(dots.shape[:2])
    width, height = (max(32, round(side * scale / 32) * 32) for side in (dots.shape[1], dots.shape[0]))
    small = cv2.resize(dots, (width, height)).astype(np.float32) / 255
    text.setInput(((small - (0.485, 0.456, 0.406)) / (0.229, 0.224, 0.225)).astype(np.float32).transpose(2, 0, 1)[None])
    chance = text.forward()[0, 0]
    out = []
    for contour in cv2.findContours((chance > there).astype(np.uint8), cv2.RETR_LIST, cv2.CHAIN_APPROX_SIMPLE)[0]:
        x, y, w, h = cv2.boundingRect(contour)
        inside = np.zeros((h, w), np.uint8)
        cv2.drawContours(inside, [contour - (x, y)], -1, 1, -1)
        if min(w, h) < 3 or chance[y:y + h, x:x + w][inside > 0].mean() < sure:
            continue
        # The model marks the middle of a line; this is how much further it reaches.
        more = cv2.contourArea(contour) * grown / max(1, cv2.arcLength(contour, True))
        x0, y0, x1, y1 = max(0, x - more), max(0, y - more), min(width, x + w + more), min(height, y + h + more)
        out.append([float(x0 / width), float(y0 / height), float((x1 - x0) / width), float((y1 - y0) / height)])
    return out
