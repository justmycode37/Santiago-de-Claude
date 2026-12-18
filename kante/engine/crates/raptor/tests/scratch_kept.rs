//! What the plan searches keep between requests, counted on the heap: searches through vias add nothing to what
//! searches without keep. (A process of its own, so that no other test's allocations are counted.)

#[global_allocator]
static ALLOC: kante_core::mem::CountingAlloc = kante_core::mem::CountingAlloc;

#[allow(dead_code)]
#[path = "../src/testutil.rs"]
mod testutil;

use kante_core::mem::{heap, heap_peak, reset_peak};
use kante_core::time::{Date, Secs};
use kante_core::{LiveView, Mode, TripIdx, TripLive};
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

    plan(&[]);
    let plain = heap();
    assert!(plain > 0, "the counting allocator is not in use");
    // (lists that grow, and the distance search's pages, which all searches share)
    let slack = 256 << 10;
    reset_peak();
    plan(&three);
    // what it dropped is left to the server's trim loop to hand back, once, not trimmed after each search
    assert!(kante_core::pool::take_freed(), "the via search did not tell the trim loop");
    // the 3-via search's own working memory: the windows of its maps (5 bytes per layer stop) and its slots
    let peak = heap_peak();
    plan(&one);
    plan(&[]);
    let mixed = heap();
    eprintln!(
        "kept after a plain search {:.2} MB; after plain, 3-via, 1-via, plain {:.2} MB; at most {:.2} MB during the 3-via search",
        plain as f64 / 1e6,
        mixed as f64 / 1e6,
        peak as f64 / 1e6
    );
    assert!(peak < plain + 4 * 10_005 * 5 + (1 << 20), "the 3-via search held {} bytes more", peak - plain);
    assert!(mixed < plain + slack, "via searches kept {} bytes more", mixed as isize - plain as isize);

    // Several plain sets kept idle (plain searches at once): a 3-via search leaves them as they are.
    // Each search waits for the others once it holds its set (the engine reads `max_delay` then), so four are made.
    struct Hold<'a>(&'a std::sync::Barrier);
    impl LiveView for Hold<'_> {
        fn trip(&self, _: Date, _: TripIdx) -> Option<&TripLive> {
            None
        }
        fn max_delay(&self) -> Secs {
            self.0.wait();
            0
        }
    }
    let go = std::sync::Barrier::new(4);
    let hold = Hold(&go);
    std::thread::scope(|t| {
        for _ in 0..4 {
            t.spawn(|| assert!(!rt.plan(&Query { live: Some(&hold), ..q }).is_empty()));
        }
    });
    let warm = heap();
    plan(&three);
    let after = heap();
    eprintln!("plain sets kept: {:.2} MB; after a 3-via search {:.2} MB", warm as f64 / 1e6, after as f64 / 1e6);
    assert!(after < warm + slack, "the 3-via search kept {} bytes more", after as isize - warm as isize);
}
