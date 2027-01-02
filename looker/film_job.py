"""film_look.look() for one file. Reads {"path", "size": bytes, "seconds"}, writes what it found, both as JSON."""
import base64, json, sys
import film_file, film_look

asked = json.load(sys.stdin)
with film_file.Same(asked["path"], asked["size"]):
    line = film_look.look(asked["path"], asked["seconds"])
print(json.dumps({"line": line and base64.b64encode(line).decode()}))
