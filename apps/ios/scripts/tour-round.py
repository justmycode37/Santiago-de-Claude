# The first page of the tour (docs/tour.md): several shots one after the other, each going out of focus into the next and the last into the first, to be played round and round.
# The film begins and ends in the middle of the last change, at its softest, so that nothing is seen where it starts again.
# Usage: uv run --with numpy --with opencv-python-headless python scripts/tour-round.py <out.mov> <width> <crf> <preset> <shot.mov> …      (scripts/tour-film.sh calls it)
import itertools, subprocess, sys
import numpy as np, cv2

out, width, crf, preset, shots = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5:]
FPS, CHANGE = 60, 66  # pictures a second, and of a change (`TourReel.change`)
W, H = width, round(width * 2868 / 1320 / 2) * 2
SOFT = W * 0.045  # how far out of focus, at the middle of a change
colours = "-color_primaries bt709 -color_trc iec61966-2-1 -colorspace bt709".split()


def reader(path):
    vf = f"scale={W}:{H}:in_color_matrix=bt709:in_range=tv:out_range=pc:flags=lanczos,format=rgb48le"
    return subprocess.Popen(
        ["ffmpeg", "-nostdin", "-v", "error", "-i", path, "-vf", vf, "-f", "rawvideo", "-"],
        stdout=subprocess.PIPE,
        bufsize=W * H * 6 * 2,
    )


def pictures(path):
    p = reader(path)
    n = W * H * 6
    while len(b := p.stdout.read(n)) == n:
        yield np.frombuffer(b, np.uint16).reshape(H, W, 3)


def soft(a, sigma):
    if sigma < 0.4:
        return a.astype(np.float32)
    k = 1  # (a wide blur of a small picture looks the same, and takes a fraction of the time)
    while sigma / k > 6 and k < 16:
        k *= 2
    s = (
        cv2.resize(a.astype(np.float32), (W // k, H // k), interpolation=cv2.INTER_AREA)
        if k > 1
        else a.astype(np.float32)
    )
    s = cv2.GaussianBlur(s, (0, 0), sigma / k, borderType=cv2.BORDER_REPLICATE)
    return cv2.resize(s, (W, H), interpolation=cv2.INTER_CUBIC) if k > 1 else s


ease = lambda x: x * x * (3 - 2 * x)


def counted(path):
    return int(
        subprocess.check_output(
            [
                "ffprobe",
                "-v",
                "error",
                "-count_packets",
                "-select_streams",
                "v",
                "-show_entries",
                "stream=nb_read_packets",
                "-of",
                "csv=p=0",
                path,
            ]
        ).split(b",")[0]
    )


def change(i, a, b):  # picture i of CHANGE: out of a into b
    t = (i + 0.5) / CHANGE
    s = SOFT * ease(1 - abs(2 * t - 1))
    w = ease(min(max((t - 0.25) / 0.5, 0), 1))
    x = soft(a, s) * (1 - w) if w < 1 else 0
    y = soft(b, s) * w if w > 0 else 0
    return np.clip(x + y, 0, 65535).astype(np.uint16)


counts = [counted(s) for s in shots]
x265 = "log-level=error:keyint=120:open-gop=0:colorprim=bt709:transfer=iec61966-2-1:colormatrix=bt709"
enc = subprocess.Popen(
    [
        "ffmpeg",
        "-nostdin",
        "-v",
        "error",
        "-y",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgb48le",
        "-s",
        f"{W}x{H}",
        "-r",
        str(FPS),
        "-i",
        "-",
        "-vf",
        "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p10le",
        "-c:v",
        "libx265",
        "-preset",
        preset,
        "-crf",
        crf,
        "-pix_fmt",
        "yuv420p10le",
        "-tag:v",
        "hvc1",
        *colours,
        "-x265-params",
        x265,
        "-movflags",
        "+faststart",
        out,
    ],
    stdin=subprocess.PIPE,
)
half = CHANGE // 2
last = list(
    itertools.islice(pictures(shots[-1]), counts[-1] - CHANGE, None)
)  # the tail of the last shot, for the beginning and the end
first = None
total = 0


def put(a):
    global total
    enc.stdin.write(a.tobytes())
    total += 1


tail = last
for n, shot in enumerate(shots):
    head, keep = [], []
    for i, a in enumerate(pictures(shot)):
        if i < CHANGE:
            if n == 0:
                head.append(a.copy())
                if i >= half:
                    put(change(i, tail[i], a))
            else:
                put(change(i, tail[i], a))
        elif i < counts[n] - CHANGE:
            put(a)
        else:
            keep.append(a.copy())
    if n == 0:
        first = head
    tail = keep
for i in range(half):
    put(change(i, last[i], first[i]))
enc.stdin.close()
enc.wait()
print(out, total, "pictures", total / FPS, "s")
