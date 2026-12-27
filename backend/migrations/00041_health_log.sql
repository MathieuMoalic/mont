CREATE TABLE health_log (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    kind TEXT NOT NULL CHECK (kind IN ('journal', 'caffeine', 'alcohol')),
    logged_at TEXT NOT NULL,
    note TEXT,
    amount REAL,
    percent REAL
);

CREATE INDEX health_log_logged_at ON health_log (logged_at);
