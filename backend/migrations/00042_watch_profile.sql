CREATE TABLE watch_profile (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    birth_date TEXT,
    height_cm INTEGER,
    sex TEXT CHECK (sex IN ('male', 'female', 'other'))
);
