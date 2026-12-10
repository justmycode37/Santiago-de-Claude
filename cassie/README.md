# Cassie's server

The backend of Santiago's Cassie add-on: a voice assistant for Swiss public transport, ported from the team's Hack
Apertus project [Cassie](https://github.com/niknal357/Hack-Apertus-Cassie). What she does and how: [docs/cassie.md](../docs/cassie.md).

```bash
uv sync                       # --extra stt for speech recognition
uv run python -m cassie       # ws://127.0.0.1:8787/ws, /api/health
uv run --group dev pytest     # the tests, offline
```

| File | What it is |
| --- | --- |
| `cassie/server.py` | the WebSocket the add-on talks to, and `/api/health` |
| `cassie/brain.py` | one turn: emergency check, reading, looking up, answering |
| `cassie/reader.py` | what was asked (Apertus, else rules in de/fr/it/en) |
| `cassie/transit.py` | stations, connections, departures (transport.opendata.ch) |
| `cassie/answers.py` | the sentences and cards, built by code |
| `cassie/knowledge.py` | travel notes: tickets, travelcards, bikes, dogs, accessibility … |
| `cassie/safety.py` | emergency words and numbers |
| `cassie/stt.py`, `cassie/stt_local.py` | Swiss German speech recognition (Cassie's) |
| `cassie/tts.py` | Cassie's voice service, if there is one |
| `cassie/llm.py` | the Apertus client |
