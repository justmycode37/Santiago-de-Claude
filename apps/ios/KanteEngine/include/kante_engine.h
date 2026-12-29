// The team's engine as a library: the server's own answering code over those parts of the timetable and the map that a
// question needs (engine/rust/crates/client, src/ffi.rs).
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// The engine with all that goes on round it, the same in every app (src/session.rs): when it opens, sleeps and closes, whose question is next, which files
// are fetched, how old live data may be. The app tells it what happened, then does what kante_session_next() says until that is KANTE_WAIT. By one thread at
// a time: a call of kante_session_next() may take a second. `now`, `came`: ms on a clock that goes on while the phone sleeps, and never back.
typedef struct KanteSession KanteSession;

enum {
  KANTE_WAIT = 0,       // nothing to do until something happens, or it is `ms` (-1: no such time)
  KANTE_MORE = 1,       // to call it again, as soon as it is told what happened meanwhile
  // code 1 reads only kept files. On a miss report status 0 without a network request.
  KANTE_GET = 2,        // to fetch `data` ("path\netag") from the server for `id`, `ms` being the longest pause; then kante_session_got().
                        // What lies in client/<release>/ never changes: it is kept, also when it comes too late, and taken from there; asked for again
                        // while it is on its way, it is not fetched twice
  KANTE_DROP = 3,       // the kept file `data` (a path) is no good
  KANTE_NOTE = 4,       // `data` is to be kept for kante_session_new() at the next start
  KANTE_ROOM = 5,       // whether there is memory and storage: kante_session_room()
  KANTE_SAID = 6,       // the answer to `id`: `data` its message, `code` 1: with the server's live data, 0: it has none for this timetable, 2: there may be some, which was too
                        // slow or did not come
  KANTE_SAID_NO = 7,    // the answer to `id`: `code` the gRPC status, `data` what is said of it
  KANTE_NOT_NOW = 8,    // no answer to `id`: something is missing that cannot be had now, a file or live data (unless `alone`). `code` 0: asking
                        // again changes nothing, 1: not ready yet, 2: only the footpaths for few stairs and none are missing, and on their way, 3: those are
                        // missing and not being loaded
  KANTE_SERVERS = 9,    // no answer to `id`: only the server has it
  KANTE_STATE = 10,     // `code` 0: closed, 1: open, 2: asleep (it has no memory, and opens with the next question)
  KANTE_TIDY = 11,      // what is kept of other releases than `data` may go, and of very many files those not used for long
  KANTE_LOG = 12,       // `data` for the log
  KANTE_ENDED = 13,     // after a mistake in it: it does nothing any more, and answers nothing. A new one is to be told that the app is in front
  KANTE_PATHS = 14,     // how the footpaths for few stairs and none stand, each time that it changes. `code` 0: missing and not being loaded, 1: on their way,
                        // 2: there, and a trip that failed for want of them is worth asking for again
};
/// Freed with kante_task_free().
typedef struct { int32_t kind, code; uint64_t id; int64_t ms; uint8_t *data; size_t len; } KanteTask;

/// `folder`: for what it unpacks (100 MB, `<release>/*.kept` and `*.sum`), read by the system where it lies: that takes no memory of the app. `noted`: what
/// KANTE_NOTE said, or null. `ways`: while the disk is too full for the map to lie there too, a question that needs more ways of it than this is for the
/// server (100,000 take about 100 MB of memory then); 0: 300,000.
KanteSession *kante_session_new(const char *folder, const uint8_t *noted, size_t len, size_t threads, size_t ways, int64_t now);
void kante_session_free(KanteSession *);
/// The app is on the screen; or it is not: then the engine is closed.
void kante_session_front(KanteSession *, bool on, int64_t now);
/// Where it could not be opened: it tries again. `online`: the device has a connection again.
void kante_session_again(KanteSession *, bool online, int64_t now);
void kante_session_memory_is_short(KanteSession *, int64_t now);
/// `method`: of the API. `alone`: the server does not answer, the timetable alone will do.
void kante_session_ask(KanteSession *, uint64_t id, const char *method, const uint8_t *request, size_t len, bool alone, int64_t now);
/// `request`: a PlanRequest whose places are likely to be asked for. `wakes`: also when it is asleep.
void kante_session_prepare(KanteSession *, const uint8_t *request, size_t len, bool wakes, int64_t now);
/// Nobody waits for this answer any more: there is none.
void kante_session_cancel(KanteSession *, uint64_t id, int64_t now);
void kante_session_room(KanteSession *, bool memory, bool storage);
/// What came of KANTE_GET: the HTTP status (0: no answer, 507: it came with `data`, but could not be kept), what is in it, the server's clock (unix s, 0: not said) and when it began to come.
void kante_session_got(KanteSession *, uint64_t id, uint32_t status, const uint8_t *data, size_t len, const char *etag, int64_t date, int64_t came, int64_t now);
KanteTask kante_session_next(KanteSession *, int64_t now);
/// The small rules shared by the apps, answered at once and on any thread: no session, no files (engine/rust/crates/rules/README.md). JSON in, JSON out:
/// KANTE_SAID with `data`, or KANTE_ENDED after a mistake in it.
KanteTask kante_rules(const uint8_t *question, size_t len);
/// What a journey says with the times this phone knows better itself: a kante.v1.HeldJourney and a kante.v1.RefreshResponse with those trips go in, a
/// kante.v1.JourneySaid comes out as KANTE_SAID; KANTE_ENDED where nothing can be said. Like kante_rules: at once, on any thread, and nothing leaves the phone.
KanteTask kante_said(const uint8_t *journey, size_t len, const uint8_t *trips, size_t trips_len);
void kante_task_free(KanteTask);
