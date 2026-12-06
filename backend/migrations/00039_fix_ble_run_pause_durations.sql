-- BLE-imported GPS runs stored the wall-clock span (route last `t`) as their
-- duration, which counts every pause. The watch only records GPS points while
-- the timer runs, so a gap > 5 s between consecutive route points is a pause
-- (verified against the TLV 4 pause markers of real payloads: route-gap sums
-- at a 5 s threshold match the marker-derived pause time within ~13 s).
-- Recompute active duration for those runs; treadmill runs and Gadgetbridge /
-- GPX imports are left alone (no route, or already pause-aware).
WITH pts AS (
    SELECT r.id AS run_id, CAST(j.value ->> 't' AS INTEGER) AS t
    FROM runs r, json_each(r.route_json) j
    WHERE r.source_file LIKE 'ble-%'
      AND r.treadmill = 0
      AND json_array_length(r.route_json) > 1
),
gaps AS (
    SELECT run_id, SUM(t2 - t) AS paused
    FROM (
        SELECT run_id, t, LEAD(t) OVER (PARTITION BY run_id ORDER BY t) AS t2
        FROM pts
    )
    WHERE t2 IS NOT NULL AND t2 - t > 5
    GROUP BY run_id
),
spans AS (
    SELECT run_id, MAX(t) AS span FROM pts GROUP BY run_id
)
UPDATE runs
SET duration_s = CAST(spans.span - COALESCE(gaps.paused, 0) AS INTEGER)
FROM spans
LEFT JOIN gaps ON gaps.run_id = spans.run_id
WHERE runs.id = spans.run_id
  AND runs.source_file LIKE 'ble-%'
  AND runs.treadmill = 0;
