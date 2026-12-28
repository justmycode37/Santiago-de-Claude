"""One at a time on this Mac: many build vehicles at once, and it has other work, too."""

import fcntl, os, sys
from pathlib import Path


def wait():
    """Until nobody else builds or draws vehicles; held until this program ends."""
    os.nice(10)
    p = Path.home() / 'Library/Caches/santiago-vehicles/turn'
    p.parent.mkdir(parents=True, exist_ok=True)
    f = open(p, 'w')
    wait.file = f
    try:
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print('(waiting for its turn)', file=sys.stderr, flush=True)
        fcntl.flock(f, fcntl.LOCK_EX)


def again():
    """Lets whoever waits go first: between two vehicles of many."""
    import time

    fcntl.flock(wait.file, fcntl.LOCK_UN)
    time.sleep(0.3)
    fcntl.flock(wait.file, fcntl.LOCK_EX)
