CREATE TABLE IF NOT EXISTS licenses (
    label TEXT PRIMARY KEY NOT NULL,
    digest TEXT NOT NULL UNIQUE,
    mac TEXT UNIQUE,
    machine TEXT UNIQUE,
    CHECK ((mac IS NULL) = (machine IS NULL))
);
