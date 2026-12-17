-- Run in Perfetto on a short release trace containing isolated taps.
-- Use the system Back button to dismiss each popup. No drags or multi-touch.
-- Each down/up pair must produce exactly two touchscreen input events.
-- Measures the next displayed app frame, which may be an animation frame.
-- Confirm the intended UI appeared separately with a recording or screenshot.
WITH main AS (
  SELECT s.name, s.ts, s.dur
  FROM slice s
  JOIN thread_track t ON t.id = s.track_id
  JOIN thread th ON th.utid = t.utid
  JOIN process p ON p.upid = th.upid
  WHERE p.name = 'app.omniroute.santiago' AND p.pid = th.tid
), events AS (
  SELECT ts, dur, row_number() OVER (ORDER BY ts) AS n
  FROM main
  WHERE name GLOB 'deliverInputEvent src=0x1002 *'
), frames AS (
  SELECT ts, dur, CAST(substr(name, length('Choreographer#doFrame ') + 1) AS INTEGER) AS token
  FROM main
  WHERE name GLOB 'Choreographer#doFrame [0-9]*'
), taps AS (
  SELECT n / 2 AS tap, ts, dur, (SELECT min(f.ts) FROM frames f WHERE f.ts >= e.ts) AS frame_ts
  FROM events e
  WHERE n % 2 = 0
), layers AS (
  -- Showing the map behind search can attach several SurfaceView transactions
  -- to the same frame. Prefer the app window that paints the card, once per tap.
  SELECT t.tap, a.ts + a.dur AS finish, d.ts + d.dur AS present, a.jank_type,
         row_number() OVER (
           PARTITION BY t.tap
           ORDER BY d.ts IS NULL, a.layer_name LIKE '%SurfaceView%',
                    a.ts + a.dur DESC, a.id
         ) AS priority
  FROM taps t
  JOIN frames f ON f.ts = t.frame_ts
  JOIN actual_frame_timeline_slice a
    ON a.surface_frame_token = f.token AND a.layer_name LIKE '%app.omniroute.santiago%'
  LEFT JOIN actual_frame_timeline_slice d
    ON d.display_frame_token = a.display_frame_token AND d.layer_name IS NULL
)
SELECT t.tap,
       round(t.dur / 1e6, 2) AS up_handler_ms,
       round((f.ts - t.ts) / 1e6, 1) AS wait_ms,
       round(f.dur / 1e6, 1) AS main_frame_ms,
       round((l.finish - t.ts) / 1e6, 1) AS app_finish_ms,
       round((l.present - t.ts) / 1e6, 1) AS next_present_ms,
       l.jank_type
FROM taps t
LEFT JOIN frames f ON f.ts = t.frame_ts
LEFT JOIN layers l ON l.tap = t.tap AND l.priority = 1
ORDER BY t.tap;
