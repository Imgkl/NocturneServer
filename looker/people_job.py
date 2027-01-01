"""Who is in a film, from the faces one pass over it has found, and from the portraits of its cast.

Reads {"faces": people.Faces, packed, "cast": [{"id", "numbers": of the portrait} or {"id", "picture": the portrait}]}, writes
{"numbers": {id: of every new portrait, null without a face in it}, "seen": {id: [[from, to]]}, "known": people.Known, packed}.
"seen" has everybody there is a face to compare with, also those who were never found. Bytes are base64."""
import base64, json, sys
import numpy as np
import people

asked = json.load(sys.stdin)
cast, new = {}, {}
for person in asked["cast"]:
    if person.get("numbers"):
        cast[person["id"]] = np.frombuffer(base64.b64decode(person["numbers"]), np.float32)
        continue
    try:
        face = people.portrait(base64.b64decode(person["picture"]))
    except Exception:                # a broken portrait says nothing about the others
        face = None
    new[person["id"]] = None if face is None else base64.b64encode(face.tobytes()).decode()
    if face is not None:
        cast[person["id"]] = face
faces = people.Faces.unpack(base64.b64decode(asked["faces"]))
known, names = people.learn(faces, cast)
pictures, place = faces.rows[:, people.PICTURE].astype(int), {name: i for i, name in enumerate(known.ids.tolist())}
seen = {i: people.spans(faces.times, float(faces.end), pictures[names == place[i]].tolist()) if i in place else [] for i in cast}
print(json.dumps({"numbers": new, "seen": seen, "known": base64.b64encode(known.pack()).decode()}))
