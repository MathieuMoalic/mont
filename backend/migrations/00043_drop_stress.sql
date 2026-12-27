DROP TABLE IF EXISTS stress_samples;
DELETE FROM watch_sync_state WHERE data_type = 19;
DELETE FROM ble_sync_log WHERE kind = 'stress';
