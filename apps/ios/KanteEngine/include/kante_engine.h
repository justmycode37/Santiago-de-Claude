// The team's engine as a library: the server's own answering code over those parts of the timetable and the map that a
// question needs (engine/rust/crates/client, src/ffi.rs). One engine is used by one thread at a time.
#pragma once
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
