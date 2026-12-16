#!/usr/bin/env python3
"""CLI entrypoint for OGC API Features house-coordinate states (bb, sl); delegates to inspire_ad_wfs.py."""
import os, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from inspire_ad_wfs import main

if __name__ == "__main__":
    sys.exit(main(default_max=3600))
