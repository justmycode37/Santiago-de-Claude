// The map's engine (engine/rust/crates/map; docs/map-engine.md) for the apps of the phones. One thread at a time uses a map. Lengths are
// points from the map's top left, times are seconds of one clock that only goes forward, angles are degrees.
#ifndef KANTE_MAP_H
#define KANTE_MAP_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct KanteMap KanteMap;
typedef struct {
    double lon, lat, zoom, bearing, pitch;
} KanteMapView;

// `on`: a CAMetalLayer, or an ANativeWindow. `ratio`: pixels a point. `style`: as MapLibre has them. Null: this device cannot draw it.
KanteMap *kante_map_new(void *on, double width, double height, double ratio, const char *style, KanteMapView view);
void kante_map_free(KanteMap *map);
// Another surface, or null before the one it has goes away.
bool kante_map_show_on(KanteMap *map, void *on);
// The names and the signs of the map on a surface of their own, which lies over what the app draws on the ground; it is
// clear where there are none, and as large as the other. Null: they are drawn with the ground.
bool kante_map_show_above(KanteMap *map, void *on);
void kante_map_resize(KanteMap *map, double width, double height, double ratio);
bool kante_map_style(KanteMap *map, const char *style);

// A complete snapshot of one data stream. Hit returns JSON or null. Copy it before calling the map again.
bool kante_map_update(KanteMap *map, const char *channel, const char *json);
const char *kante_map_hit(KanteMap *map, const char *channel, double x, double y);

// Goes on to `now` and draws. False: nothing moves, and no frame is needed until something is told to the map.
bool kante_map_frame(KanteMap *map, double now);
// After a frame: the ground looks unlike that of the frame before. False: at most the signs moved, so what an app has
// drawn of the ground and over it can stay (docs/map-engine.md, "Two surfaces").
bool kante_map_ground_changed(KanteMap *map);

// After each frame, until it is 0. 1: `address` is to be fetched for `id` (read it before the next call). 2: nobody waits for `id` any more.
int32_t kante_map_ask(KanteMap *map, uint32_t *id, const char **address);
// `file` null: there is none. `failed`: it could not be had now; the map asks again.
void kante_map_answer(KanteMap *map, uint32_t id, const uint8_t *file, size_t size, bool failed);

// `what`: 0 down, 1 moved, 2 up, 3 the system took all of them away.
void kante_map_finger(KanteMap *map, int32_t what, int64_t id, double x, double y, double now);
// After each frame, until it is 0. 1: a tap at `x`, `y`. 2: a finger has taken the camera. 3, 4: they laid the map flat, or tilted it.
int32_t kante_map_event(KanteMap *map, double *x, double *y);

KanteMapView kante_map_view(KanteMap *map);
// `takes`: seconds, 0: at once.
void kante_map_go(KanteMap *map, KanteMapView view, double takes);
void kante_map_tilt(KanteMap *map, bool on);
// Reduce Motion: nothing glides.
void kante_map_calm(KanteMap *map, bool on);
#endif
