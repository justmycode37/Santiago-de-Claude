//! What the plan searches keep between requests, counted on the heap: searches through vias add nothing to what
//! searches without keep. (A process of its own, so that no other test's allocations are counted.)

#[global_allocator]
static ALLOC: kante_core::mem::CountingAlloc = kante_core::mem::CountingAlloc;

#[allow(dead_code)]
#[path = "../src/testutil.rs"]
mod testutil;

use kante_core::mem::{heap, heap_peak, reset_peak};
use kante_core::Mode;
use kante_raptor::{Query, Router, Via};
use std::sync::Arc;
use testutil::*;

#[test]
fn via_searches_keep_no_more_than_plain_ones() {
    let mut b = Builder::new();
    let s: Vec<_> = ["A", "V1", "V2", "V3", "Z"].iter().map(|n| b.stop(n)).collect();
    for i in 0..10_000 {
        b.stop(&format!("x{i}"));
    }
    let l = b.line("1", Mode::Rail);
    let p = b.pattern(l, &s);
    b.trips_every(p, hm(8, 0), 600, 12, &[0, 600, 1200, 1800, 2400]);
    let built = b.build();
    let fp = footpaths(built.tt.stops.len(), &[]);
    let rt = Router::new(Arc::new(built.tt));
    let (acc, egr) = ([(s[0], 0)], [(s[4], 0)]);
    let q = Query { window: 3600, ..Query::new(D0 + 3, hm(7, 50), &acc, &egr, &fp) };
    let (v1, v2, v3) = ([s[1]], [s[2]], [s[3]]);
    let one = [Via { stops: &v2, ..Default::default() }];
    let three = [Via { stops: &v1, ..Default::default() }, Via { stops: &v2, ..Default::default() }, Via { stops: &v3, ..Default::default() }];
    let plan = |via| {
        let js = rt.plan(&Query { via, ..q });
        assert!(!js.is_empty());
    };

    let base = heap();
    plan(&[]);
    let plain = heap();
    assert!(plain > 0, "the counting allocator is not in use");
    // one set of labels: 313 bytes per stop
    let layer = 10_005 * 313;
    reset_peak();
    plan(&three);
    // the 3-via search's four sets take the idle plain set's room: three more at most, not four
    let peak = heap_peak();
    plan(&one);
    plan(&[]);
    let mixed = heap();
    eprintln!(
        "kept after a plain search {:.1} MB; after plain, 3-via, 1-via, plain {:.1} MB; at most {:.1} MB during the 3-via search",
        plain as f64 / 1e6,
        mixed as f64 / 1e6,
        peak as f64 / 1e6
    );
    assert!(peak < plain + 3 * layer + layer / 4, "the 3-via search held {} bytes more", peak - plain);
    assert!(mixed < plain + layer / 4, "via searches kept {} bytes more", mixed as isize - plain as isize);

    // Several plain sets kept idle (plain searches at once): the 3-via search's four sets take the room of as many.
    let sets = |h: usize| ((h as f64 - base as f64) / layer as f64).round() as usize;
    for _ in 0..20 {
        let go = std::sync::Barrier::new(4);
        std::thread::scope(|t| {
            for _ in 0..4 {
                t.spawn(|| {
                    go.wait();
                    plan(&[]);
                });
            }
        });
        if sets(heap()) >= 4 {
            break;
        }
    }
    let warm = heap();
    let k = sets(warm);
    assert!(k >= 2, "plain searches at once kept only {k} sets");
    reset_peak();
    plan(&three);
    let peak = heap_peak();
    eprintln!("{k} plain sets kept: {:.1} MB; at most {:.1} MB during a 3-via search", warm as f64 / 1e6, peak as f64 / 1e6);
    assert!(peak < warm + 4usize.saturating_sub(k) * layer + layer / 4, "the 3-via search held {} bytes more", peak - warm);
}
