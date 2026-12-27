ALTER TABLE watch_profile ADD COLUMN max_hr INTEGER;
-- JSON array with the lowest heart rate of zones 2 to 5; NULL for the defaults.
ALTER TABLE watch_profile ADD COLUMN zone_limits TEXT;
-- JSON array of [seconds since the start, heart rate], for runs without a track.
ALTER TABLE runs ADD COLUMN hr_json TEXT;

-- The watch sends a night again each time it extends it: only the latest
-- version of a session counts, and one without any sleep holds nothing.
DELETE FROM sleep_sessions
WHERE deep_min + light_min + rem_min <= 0
   OR sleep_end_min <= sleep_start_min
   OR EXISTS (
       SELECT 1 FROM sleep_sessions newer
       WHERE newer.midnight_ts = sleep_sessions.midnight_ts
         AND newer.sleep_start_min = sleep_sessions.sleep_start_min
         AND newer.ts > sleep_sessions.ts
         AND newer.deep_min + newer.light_min + newer.rem_min > 0
         AND newer.sleep_end_min > newer.sleep_start_min
   );
DELETE FROM sleep_stages WHERE session_ts NOT IN (SELECT ts FROM sleep_sessions);
