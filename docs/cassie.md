# Santi, the voice assistant (add-on)

Santi is Santiago's voice assistant. She is based on Cassie, the voice assistant the team built for the CSS challenge
at Hack Apertus Basel ([github.com/niknal357/Hack-Apertus-Cassie](https://github.com/niknal357/Hack-Apertus-Cassie)), brought to Santiago as
an add-on and tuned for public transport instead of health insurance. You say where you want to go, in Swiss German,
German, French, Italian or English; she answers aloud with the times, platforms, lines and changes from the timetable,
shows the connections, and opens the one you tap as Santiago's journey.

Get it in Settings › Add-ons › **Santi, voice assistant**. A black round button then sits at the bottom right of the
map (the `map.buttons` extension point) and one in a journey's action bar. Both open her page.

## What she does

| You say | She does |
| --- | --- |
| "Wie komme ich nach Zürich HB?", "De Genève à Lausanne demain à 7h30", "I need to be in Bern by 6 pm" | the next connections from where you are (or from the place said, at the time said, leaving or arriving by): the ride, its platform or stop edge, when you arrive, the changes, a delay, the next one. Tapping a connection opens it in Santiago at its time |
| "Wann fährt das nächste Tram?", "Abfahrten ab Wankdorf" | the next departures from the nearest stop that has that kind of vehicle, or from the stop said. "Show … on the map" flies there |
| "Wie komme ich nach Hause?", "to work" | the trip to Home or Work as saved in Santiago |
| "Kann ich meinen Hund mitnehmen?", "Was bringt ein Halbtax?", bikes, children, accessibility, delays and refunds, lost property, platform sectors, night services, what Santiago can do | a short answer from her travel notes (`cassie/cassie/knowledge.py`), with where it comes from |
| words of an emergency | the emergency numbers (112, 117, 144, 118) and the SBB Transport Police, as buttons to call, before anything else |
| anything else | that she knows trains, buses and trams, and an example |

Talking while she speaks stops her (her answer is dropped on the server too). The microphone can be switched off, and
questions can be typed.

## How it works

```
Santiago (src/extensions/cassie/)                         Santi's server (cassie/, Python)
  microphone → speech detection → WAV  ──── WebSocket ───▶  speech to text (Swiss German Whisper, on the server)
  context: where you are, the journey,                      emergency words? → fixed handover
           Home and Work, the language                      read the question (Apertus, else rules)
  captions, cards, the orb's figure    ◀─── sentences ────  timetable (transport.opendata.ch) → sentences by code
  her voice, or the browser's                               travel notes (Apertus may rephrase, under a number guard)
                                                            her voice (css-tts) if TTS_URL is set
```

- **Nothing she says about a trip comes from the model.** Apertus only reads the question (one short call, JSON out);
  times, platforms, lines and changes are put into fixed sentences by code (`cassie/cassie/answers.py`). Travel notes
  may be rephrased by the model, but an answer with a number the notes do not have is replaced by the note itself.
  This is Santi's own design: one model call that reads, code for the rest.
- **Without a model** (no `LLM_BASE_URL`) questions are read by rules in the four languages, and travel notes are
  read out as they are. **Without speech recognition** (`STT=off`, or its packages not installed) questions are typed.
  **Without her voice service** the browser speaks her sentences (Swiss voices first).
- **The orb** is hers (a ball of water that turns into figures), in grey: it moves with the voice, and turns into the
  time the ride leaves with its vehicle, the next departure, or a pictogram for a travel note. Pictograms are
  Ionicons ([NOTICE](../src/extensions/cassie/NOTICE.md)), made by `tools/make-cassie-icons.mts`.
- **Colours**: greys and black only (`cassie.css`), in both themes, so the map's line colours stay the only colours.

## Running her server

```bash
cd cassie
uv sync                     # add --extra stt for speech recognition (Whisper; ~3 GB the first time)
uv run python -m cassie     # http://127.0.0.1:8787, which the add-on uses by default
```

| Setting | What it does |
| --- | --- |
| `LLM_BASE_URL`, `LLM_API_KEY`, `LLM_NAME` (`LLM_FAST_NAME`) | an OpenAI-compatible endpoint with Apertus, to read questions and rephrase travel notes |
| `STT=off`, `STT_BACKEND`, `LOCAL_STT_MODEL` | speech recognition: off, `mlx` / `faster-whisper`, the model (default `Flix-AI/flix-swissgerman-full`) |
| `TTS_URL`, `TTS_DIALECT=0` | Santi's voice service (css-tts of the Santi project, NVIDIA GPU); Standard instead of Swiss German |
| `CASSIE_HOST`, `CASSIE_PORT` | where it listens (default `127.0.0.1:8787`) |
| `CASSIE_ORIGINS` | the pages allowed to connect (default the dev server and the live app) |
| `CASSIE_TOKEN` | if set, the page must send it (`?cassieToken=` in the app's address) |

In the app, `cassieUrl` in `config.js` names another server ('' switches Santi off); `?cassie=` in the address may only
pick one on this machine or switch it off, since what you say goes there. The dependable way to try her is the app
from `npm run dev` with her server beside it: the live app on GitHub Pages may reach a server on `127.0.0.1` too, but
browsers may ask first whether a site may talk to this computer, or refuse. The microphone needs HTTPS or `localhost`.

## Privacy

Her page opens the microphone only when you open it, and lets go of it when it closes. What you say, where you are, the
journey open and your Home and Work go to her server only, which keeps nothing after the conversation and logs no
content. That server asks transport.opendata.ch for the timetable (with the places, not your words), the Apertus
endpoint you configured for your words as text, and her voice service for her sentences.

## Tests

`node tools/test_cassie.mts` (in `npm test`): where the server is, reading its messages, WAV, speech detection, the
orb's figures. `cd cassie && uv run --group dev pytest`: the timetable client, reading questions, the answers, the
emergency handover, the server's protocol (also in CI).
