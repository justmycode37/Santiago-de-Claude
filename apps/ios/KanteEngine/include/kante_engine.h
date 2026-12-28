// The team's engine as a library: the server's own answering code over those parts of the timetable and the map that a
// question needs (engine/rust/crates/client, src/ffi.rs). One engine is used by one thread at a time.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct KanteHandle KanteHandle;

enum {
  KANTE_DONE = 0,    // `data`: the answer's message
  KANTE_WANTS = 1,   // `data`: the names of the files that are missing, one a line: kante_add() them and ask again
  KANTE_REFUSED = 2, // `code`: the gRPC status, `data`: what is said of it
  KANTE_FAILED = 3,  // `data`: why
  KANTE_BROKEN = 4,  // the engine is not to be used any more, only freed
};
/// Freed with kante_reply_free().
typedef struct { int32_t kind, code; uint8_t *data; size_t len; } KanteReply;

/// Of the files it reads: `format` in the server's client/release.json has to be the same.
uint32_t kante_format(void);
/// `base`: the file of that name. `out`: the engine, null when it failed.
KanteReply kante_new(const uint8_t *base, size_t len, size_t threads, KanteHandle **out);
/// The same with what is unpacked of `base` in files in `folder` (100 MB), read by the system where they lie: that takes no memory of the app. `release`: its name. `base` null: with those of last time; KANTE_WANTS when there are none of this release.
/// `ways`: a question that needs more ways of the map than this is for the server (100,000 take about 100 MB while it is worked out); 0: 300,000.
/// (After KANTE_BROKEN what is in `folder` as `*.kept` is to be deleted.)
KanteReply kante_open(const char *folder, const char *release, const uint8_t *base, size_t len, size_t threads, size_t ways, KanteHandle **out);
void kante_free(KanteHandle *);
/// Which timetable it is: live data of another one is refused.
uint64_t kante_trips(const KanteHandle *);
/// `method`: of the API (engine/proto), or "Prepare" with a PlanRequest: works out ahead what a trip from or to its places needs.
KanteReply kante_ask(KanteHandle *, const char *method, const uint8_t *request, size_t len);
/// A file that was missing. `data` null: there is no such file.
KanteReply kante_add(KanteHandle *, const char *name, const uint8_t *data, size_t len);
/// The server's live data and its clock (unix s, 0: not known). `data` null: from here on the timetable alone.
KanteReply kante_live(KanteHandle *, const uint8_t *data, size_t len, int64_t now);
/// A question that wanted files is not asked again.
void kante_give_up(KanteHandle *);
/// There is a pause: it gives back the memory that only makes the next question a little quicker (5 to 20 ms). Not between a question and its files: then
/// it does nothing.
KanteReply kante_rest(KanteHandle *);
void kante_reply_free(KanteReply);

// The engine with all that goes on round it, the same in every app (src/session.rs): when it opens, sleeps and closes, whose question is next, which files
// are fetched, how old live data may be. The app tells it what happened, then does what kante_session_next() says until that is KANTE_WAIT. By one thread at
// a time: a call of kante_session_next() may take a second. `now`, `came`: ms on a clock that goes on while the phone sleeps, and never back.
typedef struct KanteSession KanteSession;

enum {
  KANTE_WAIT = 0,       // nothing to do until something happens, or it is `ms` (-1: no such time)
  KANTE_MORE = 1,       // to call it again, as soon as it is told what happened meanwhile
  KANTE_GET = 2,        // to fetch `data` ("path\netag") from the server for `id`, `ms` being the longest pause; then kante_session_got().
                        // What lies in client/<release>/ never changes: it is kept, also when it comes too late, and taken from there; asked for again
                        // while it is on its way, it is not fetched twice
  KANTE_DROP = 3,       // the kept file `data` (a path) is no good
  KANTE_NOTE = 4,       // `data` is to be kept for kante_session_new() at the next start
  KANTE_ROOM = 5,       // whether there is memory and storage: kante_session_room()
  KANTE_BEGAN = 6,      // it comes to question `id` now
  KANTE_SAID = 7,       // the answer to `id`: `data` its message, `code` 1: with the server's live data
  KANTE_SAID_NO = 8,    // the answer to `id`: `code` the gRPC status, `data` what is said of it
  KANTE_NOT_NOW = 9,    // no answer to `id`: something is missing that cannot be had now
  KANTE_SERVERS = 10,   // no answer to `id`: only the server has it
  KANTE_NO_LIVE = 11,   // no answer to `id`: there is no live data, only the timetable (`alone`)
  KANTE_STATE = 12,     // `code` 0: closed, 1: open, 2: asleep (it has no memory, and opens with the next question)
  KANTE_TIDY = 13,      // what is kept of other releases than `data` may go, and of very many files those not used for long
  KANTE_LOG = 14,       // `data` for the log
  KANTE_ENDED = 15,     // after a mistake in it: it does nothing any more, and answers nothing. A new one is to be told that the app is in front
};
/// Freed with kante_task_free().
typedef struct { int32_t kind, code; uint64_t id; int64_t ms; uint8_t *data; size_t len; } KanteTask;

/// `folder`: for what it unpacks, in `<release>/*.kept` and `*.sum` there. `noted`: what KANTE_NOTE said, or null. `threads`, `ways`: as of kante_open().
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
/// What came of KANTE_GET: the HTTP status (0: no answer), what is in it, the server's clock (unix s, 0: not said) and when it began to come.
void kante_session_got(KanteSession *, uint64_t id, uint32_t status, const uint8_t *data, size_t len, const char *etag, int64_t date, int64_t came, int64_t now);
KanteTask kante_session_next(KanteSession *, int64_t now);
void kante_task_free(KanteTask);
