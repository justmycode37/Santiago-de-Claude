"""python -m cassie: serves Cassie on CASSIE_HOST:CASSIE_PORT (default 127.0.0.1:8787)."""
import os

import uvicorn

from .server import MAX_MESSAGE, create_app

if __name__ == "__main__":
    uvicorn.run(create_app(), host=os.environ.get("CASSIE_HOST", "127.0.0.1"),
                port=int(os.environ.get("CASSIE_PORT", "8787")), ws_max_size=MAX_MESSAGE + 1024,
                log_level=os.environ.get("CASSIE_LOG", "warning"))
