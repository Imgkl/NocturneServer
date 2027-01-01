"""The file of a film: is it the one Jellyfin described, before and after, and how is its picture shown?"""
import json, os, stat, subprocess, sys


def about(path, index):
    """width, height, wide (one dot, as shown: 1 is square), vision (the profile of Dolby Vision, or None), colours."""
    said = subprocess.run(["ffprobe", "-v", "error", "-of", "json", "-select_streams", str(index), "-show_entries",
                           "stream=width,height,sample_aspect_ratio,color_space:stream_side_data=dv_profile", path],
                          capture_output=True, text=True, timeout=60, check=True).stdout
    film = json.loads(said)["streams"][0]
    across, down = (int(v) for v in (film.get("sample_aspect_ratio") or "1:1").split(":"))
    return dict(width=film["width"], height=film["height"], wide=across / down if across > 0 and down > 0 else 1,
                vision=next((s["dv_profile"] for s in film.get("side_data_list", []) if "dv_profile" in s), None),
                colours=film.get("color_space"))


def shape(path, index):
    """Width by height as shown. The file itself knows best how wide its dots are."""
    film = about(path, index)
    return film["width"] / film["height"] * film["wide"]


class Same:
    """with Same(path, size): refuses a file that isn't the one Jellyfin described, and one that changes meanwhile."""
    def __init__(self, path, size):
        self.path, self.size = path, size

    def state(self):
        now = os.stat(self.path)
        if not stat.S_ISREG(now.st_mode) or now.st_size != self.size:
            sys.exit("this is not the file Jellyfin described")
        return now.st_ino, now.st_mtime_ns

    def __enter__(self):
        if not self.path.startswith("/"):
            sys.exit("not a file")
        self.before = self.state()

    def __exit__(self, kind, *_):
        if kind is None and self.state() != self.before:
            sys.exit("the file changed meanwhile")
