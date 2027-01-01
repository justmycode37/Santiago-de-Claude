"""Pictures of the app in an emulator, by a list of steps (.github/workflows/android.yml, "Pictures"):

    python3 apps/android/tools/pictures.py shots "open geo:46.949,7.439?z=17; wait 20; tap Close; shot start"

tap: something with these words (its text or what TalkBack says of it), the first that begins with them, once it is there; seek: the same, further down a list; type; back; wait: seconds;
open: a link (geo:47.3519,7.9079?z=17 brings the map there, and past the introduction of a first start); home; app: back into the app; at: latitude and longitude, where the phone is from now on; touch: x y in shares of the screen;
shot: a picture and what is on the screen in words beside it; dark/light; size: 720x1600 280, or reset for all of the phone's pixels; drag: x0 y0 x1 y1 in shares of the screen.
A step that finds nothing is said and passed over."""

import html, pathlib, re, shlex, subprocess, sys, time

APP = "app.omniroute.santiago"


def adb(*words, **more):
    return subprocess.run(["adb", *words], capture_output=True, timeout=90, **more).stdout


def screen():
    for _ in range(3):
        # (while something moves it writes none, and the last one would be read again)
        adb("shell", "rm", "-f", "/sdcard/ui.xml")
        adb("shell", "uiautomator", "dump", "/sdcard/ui.xml")
        text = adb("exec-out", "cat", "/sdcard/ui.xml").decode("utf8", "replace")
        if "<node" in text:
            return text
        time.sleep(2)
    return ""


def find(words):
    found = []
    for node in re.findall(r"<node [^>]*>", screen()):
        if f'package="{APP}"' not in node:
            continue
        box = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', node)
        for key in ("text", "content-desc"):
            said = html.unescape(re.search(rf'{key}="([^"]*)"', node)[1])
            if box and said.lower().startswith(words.lower()):
                found.append((len(said), [int(x) for x in box.groups()]))
    return min(found)[1] if found else None


def seek(words, wide, high):
    for _ in range(12):
        box = find(words)
        if box and box[3] < high * 0.9:
            break
        adb("shell", "input", "swipe", *(str(int(v)) for v in (wide / 2, high * 0.75, wide / 2, high * 0.5)), "2000")
        time.sleep(1.5)
    tap(words)


def tap(words):
    # (a slow emulator shows it late)
    until = time.time() + 40
    while not (box := find(words)):
        if time.time() > until:
            print("not there:", words)
            return
        time.sleep(1)
    x0, y0, x1, y1 = box
    adb("shell", "input", "tap", str((x0 + x1) // 2), str((y0 + y1) // 2))


def screen_size():
    """As it is set now."""
    return [int(x) for x in re.findall(r"(\d+)x(\d+)", adb("shell", "wm", "size").decode())[-1]]


def main(out, steps):
    out = pathlib.Path(out)
    out.mkdir(parents=True, exist_ok=True)
    wide, high = screen_size()
    # (from the first moment: the phone forgets its log after a few minutes, and with it why something ended)
    log = (out / "log.txt").open("wb")
    listener = subprocess.Popen(["adb", "logcat", "-v", "time", "*:I"], stdout=log)
    adb("shell", "am", "start", "-W", "-n", f"{APP}/.MainActivity")
    for step in filter(None, (s.strip() for s in steps.split(";"))):
        what, _, rest = step.partition(" ")
        print(step, flush=True)
        if what == "tap":
            tap(rest)
        elif what == "seek":
            seek(rest, wide, high)
        elif what == "type":
            adb("shell", "input", "text", rest.replace(" ", "%s"))
        elif what == "back":
            adb("shell", "input", "keyevent", "4")
        elif what == "wait":
            time.sleep(float(rest))
        elif what == "open":
            # (quoted: the phone's shell reads it once more)
            adb("shell", "am", "start", "-W", "-a", "android.intent.action.VIEW", "-d", shlex.quote(rest), APP)
        elif what == "at":
            lat, lon = rest.split()
            for kind in ("COARSE", "FINE"):
                adb("shell", "pm", "grant", APP, f"android.permission.ACCESS_{kind}_LOCATION")
            adb("emu", "geo", "fix", lon, lat)
        elif what == "size":
            size, density = rest.split() if " " in rest else ("reset", "reset")
            adb("shell", "wm", "size", size)
            adb("shell", "wm", "density", density)
            wide, high = screen_size()
        elif what == "home":
            adb("shell", "input", "keyevent", "3")
        elif what == "app":
            adb("shell", "am", "start", "-W", "-n", f"{APP}/.MainActivity")
        elif what == "touch":
            x, y = (float(v) for v in rest.split())
            adb("shell", "input", "tap", str(int(x * wide)), str(int(y * high)))
        elif what in ("dark", "light"):
            adb("shell", "cmd", "uimode", "night", "yes" if what == "dark" else "no")
        elif what == "drag":
            x0, y0, x1, y1 = (float(x) for x in rest.split())
            adb("shell", "input", "swipe", *(str(int(v)) for v in (x0 * wide, y0 * high, x1 * wide, y1 * high)), "600")
        elif what == "shot":
            (out / f"{rest}.png").write_bytes(adb("exec-out", "screencap", "-p"))
            (out / f"{rest}.xml").write_text(screen(), "utf8")
        else:
            print("no such step")
        time.sleep(1.5)
    listener.terminate()
    # What ended by itself: the app, the system's own processes, or all of it because one hung for a minute.
    (out / "ends.txt").write_bytes(
        adb("logcat", "-d", "-b", "crash", "-v", "time") + adb("shell", "dumpsys", "dropbox", "--print")
    )
    (out / "memory.txt").write_bytes(adb("shell", "dumpsys", "meminfo", APP) + adb("shell", "cat", "/proc/meminfo"))
    # (what the map itself complains of: a missing font or picture is said nowhere else)
    lines = (out / "log.txt").read_bytes().splitlines(keepends=True)
    (out / "map.txt").write_bytes(b"".join(line for line in lines if b"kante-map" in line))


main(sys.argv[1], sys.argv[2])
