-- The workout pointer could be moved past workouts that were never imported
-- (a second workout on the same day, or any error reply from the watch).
-- Rewind it once so the next sync walks the last 30 days again; workouts that
-- are already imported are recognised and skipped.
UPDATE watch_sync_state
SET last_sync_ts = MIN(last_sync_ts, CAST(strftime('%s', 'now', '-30 days') AS INTEGER))
WHERE data_type = 6;
