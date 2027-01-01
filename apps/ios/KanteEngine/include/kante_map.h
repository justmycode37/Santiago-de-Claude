// The map's engine (engine/rust/crates/map; docs/map-engine.md) for every host that can call C. One thread at a time uses a map. Lengths are
// points from the map's top left, times are seconds of one clock that only goes forward, angles are degrees. NaN stands for "none".
#ifndef KANTE_MAP_H
#define KANTE_MAP_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct KanteMap KanteMap;
typedef struct {
    double lon, lat, zoom, bearing, pitch;
} KanteMapView;

// ---- Its life ----

// `on`: a CAMetalLayer, or an ANativeWindow, or null: it comes later (kante_map_show_on). `ratio`: pixels a point. `style`: the style's JSON (crates/map/src/style.rs).
// There always is a map; whether it can draw is its `state`.
KanteMap *kante_map_new(void *on, double width, double height, double ratio, const char *style, KanteMapView view);
void kante_map_free(KanteMap *map);
// Another surface, or null before the one it has goes away. What had failed is tried again. False: it does not draw there now.
bool kante_map_show_on(KanteMap *map, void *on);
void kante_map_resize(KanteMap *map, double width, double height, double ratio);
bool kante_map_style(KanteMap *map, const char *style);

// A complete snapshot of one data stream; the map keeps the last of each. Hit returns JSON or null. Copy it before calling the map again.
bool kante_map_update(KanteMap *map, const char *channel, const char *json);
const char *kante_map_hit(KanteMap *map, const char *channel, double x, double y);
// The device is short of memory, or the app is not seen any more: the map gives back what its last picture does not need,
// or, shown nowhere, all but its camera, its style and its streams.
void kante_map_trim(KanteMap *map);

// ---- After each frame ----

// Goes on to `now` and draws. False: nothing moves, and no frame is needed until something is told to the map, or it is `due`.
bool kante_map_frame(KanteMap *map, double now);

// Until it is 0. 1: `address` is to be fetched for `id` (read it before the next call). 2: nobody waits for `id` any more.
int32_t kante_map_ask(KanteMap *map, uint32_t *id, const char **address);
// `file` null: there is none. `failed`: it could not be had now; the map asks again.
void kante_map_answer(KanteMap *map, uint32_t id, const uint8_t *file, size_t size, bool failed);

// Until it is 0. 1: a tap at `x`, `y`. 2: a hand begins to move the map; `x`: 0 drags it, 1 zooms, 2 turns, 3 tilts. 3, 4: it was laid flat, or
// tilted. 5, 6: the camera begins to move, whoever moves it, and it has come to rest. 7: it followed something, and a hand took it away.
// What a finger has hold of (kante_map_grip), at longitude `x` and latitude `y`: 8 it is there now, 9 it was let go there. 10: it goes back to its place; `x` 1: it was not moved, that was a tap on it.
int32_t kante_map_event(KanteMap *map, double *x, double *y);

// The map as it is now. The functions named kante_now_… answer from it on any thread, without the map.
typedef struct {
    KanteMapView view;
    double width, height;
    double left, top, right, bottom; // what covers it at its edges
    double elevation;                // metres above the sea of the ground the camera turns about; 0 while the map is flat
    double tilt, tilt_from;          // how it was chosen to lie from near, 0: flat; and from which zoom on it does
    // 0 it has no surface. 1 it draws, and there is more to come. 2 all in sight is drawn as it stays. 3 it draws what it has: files cannot be had
    // now and are asked for again. 4 it was lost, and begins again by itself with the next frame. 5 it cannot draw here (kante_map_error).
    double state;
    double flags; // 1 the camera moves or a hand has it, 2 a hand has it, 4 it follows something
    double due;   // when the next frame has to come though nothing moves and nobody touches the map; 0: none has to
} KanteMapNow;
KanteMapNow kante_map_now(KanteMap *map);
// …and as it will be once nothing that it was told moves it any more.
KanteMapNow kante_map_goal(KanteMap *map);
// Why it cannot draw, or could not. Copy it before calling the map again.
const char *kante_map_error(KanteMap *map);

// ---- The camera ----

// `what`: 0 down, 1 moved, 2 up, 3 the system took all of them away, 4 down with the mouse's button that turns the map.
void kante_map_finger(KanteMap *map, int32_t what, int64_t id, double x, double y, double now);
// 100 points are a notch of a mouse wheel; down is further away. `swipes`: two fingers on a trackpad, which sideways turn the map.
void kante_map_wheel(KanteMap *map, double x, double y, double dx, double dy, bool swipes, double now);

// Goes there and ends what it did before. NaN in `view`: as it is, or on its way somewhere as it is there; for the pitch: as it was chosen to lie there. `covered`: left, top, right and bottom there; null: as now. `how`: 0 at once, 1 straight there in `seconds`,
// 2 in a flight of so many at most (0: the usual), 3 as suits the way, 4 the same, but only if its middle is not seen already, 5 at once, by who steers it in every frame.
// Returns the seconds it takes; -1: it is there at once, 0: it stays.
double kante_map_travel(KanteMap *map, KanteMapView view, const double *covered, int32_t how, double seconds);
// The same, to where all `places` (`count` times longitude and latitude) are seen so far `apart` from what covers the edges, and no nearer than `nearest`.
double kante_map_fit(KanteMap *map, const double *places, size_t count, const double *apart, double nearest, double bearing, const double *covered, int32_t how, double seconds);
// Goes along with a place: to be told again as that moves on. `takes`: seconds until it is there, about; from far away it flies there first. NaN for `zoom` and `bearing`: as
// they are; for the place: it follows nothing any more. Dragging and turning end it (event 7); after any other finger it goes back.
void kante_map_follow(KanteMap *map, double lon, double lat, double zoom, double bearing, const double *covered, double takes);
// Something else covers the edges: a card has come, or a sheet moves. What the map goes along with, or was sent to a moment ago, comes to the
// middle of what is free now. Else the picture stays where it is, and only what is chosen comes out from under it.
void kante_map_cover(KanteMap *map, const double *covered);
// The place of what is chosen on the map; NaN: nothing is. `is_new`: it was chosen this moment.
void kante_map_choose(KanteMap *map, double lon, double lat, bool is_new);
// Whether anybody sees the map (at first: yes). Where nobody does nothing glides.
void kante_map_see(KanteMap *map, bool on);
// The finger that is down takes hold of what stands at a place, and moves that instead of the map: events 8, 9 and 10 say where it is. `how`: 0 a
// mouse, 1 a finger, which may still be a tap on it, 2 one that was held still on it. `covered`: what covers the edges in truth: let go there it goes back.
bool kante_map_grip(KanteMap *map, double lon, double lat, int32_t how, const double *covered);
// What was in the middle is seen so many points from it.
void kante_map_pan(KanteMap *map, double dx, double dy, double takes);
// So many steps nearer about a point; NaN: about the middle.
void kante_map_zoom(KanteMap *map, double steps, double x, double y, double takes, double now);
void kante_map_tilt(KanteMap *map, bool on);
// Reduce Motion: nothing glides. It may change at any time.
void kante_map_calm(KanteMap *map, bool on);

// Where a place is on the screen, on the land as it is drawn. 0: behind the eye, 1: there, 2: there, behind a hill, or over a level of a station one looks into.
int32_t kante_map_spot(KanteMap *map, double lon, double lat, double *x, double *y);
// The place at a point of the screen, on the land; false: over the horizon.
bool kante_map_place(KanteMap *map, double x, double y, double *lon, double *lat);

// ---- The camera as it was, on any thread ----

// (as if the land were flat)
bool kante_now_spot(const KanteMapNow *now, double lon, double lat, double *x, double *y);
bool kante_now_place(const KanteMapNow *now, double x, double y, double *lon, double *lat);
// West, south, east and north of all ground in sight: four numbers.
void kante_now_bounds(const KanteMapNow *now, double *bounds);
// `places`: `count` times longitude and latitude. `edges`: left, top, right and bottom; null: none.
// Whether all of them are in the part that is free.
bool kante_now_shows(const KanteMapNow *now, const double *places, size_t count, const double *edges);
// Whether what a search has found, the best first, has to be fitted: the first is covered, or none of the first five is seen.
bool kante_now_misses(const KanteMapNow *now, const double *places, size_t count, const double *edges);
// To show them all so far `apart` from what is `covered` (kante_map_fit) would change nothing worth a move.
bool kante_now_holds(const KanteMapNow *now, const double *places, size_t count, const double *covered, const double *apart, double nearest);
// The pitch it is chosen to have at a zoom.
double kante_now_lies(const KanteMapNow *now, double zoom);
#endif
