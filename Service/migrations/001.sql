-- No user content, OAuth tokens in plain text, or webhook bodies.
CREATE TABLE deployment (
    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
    identity TEXT NOT NULL,
    key_check TEXT NOT NULL,
    scope_epoch INTEGER NOT NULL DEFAULT 0,
    probe INTEGER NOT NULL DEFAULT 0
) STRICT;

CREATE TABLE transactions (
    id TEXT PRIMARY KEY,
    state_hash TEXT NOT NULL UNIQUE,
    challenge TEXT NOT NULL,
    expires INTEGER NOT NULL,
    ticket_hash TEXT UNIQUE,
    code_box TEXT,
    denied INTEGER NOT NULL DEFAULT 0
) STRICT;
CREATE INDEX transaction_expiry ON transactions(expires);

CREATE TABLE used_codes (
    code_hash TEXT PRIMARY KEY,
    expires INTEGER NOT NULL
) STRICT;
CREATE INDEX used_code_expiry ON used_codes(expires);

-- Device session keys are random bearer capabilities. Only the digest is indexed.
CREATE TABLE sessions (
    sid TEXT PRIMARY KEY,
    user_id INTEGER NOT NULL,
    generation INTEGER NOT NULL,
    access_hash TEXT NOT NULL,
    refresh_hash TEXT NOT NULL,
    expires INTEGER NOT NULL,
    access_expires INTEGER NOT NULL,
    refresh_expires INTEGER NOT NULL
) STRICT;
CREATE INDEX session_user ON sessions(user_id);
CREATE INDEX session_expiry ON sessions(expires);

CREATE TABLE rotations (
    sid TEXT NOT NULL REFERENCES sessions(sid) ON DELETE CASCADE,
    generation INTEGER NOT NULL,
    operation TEXT NOT NULL,
    old_hash TEXT NOT NULL,
    phase TEXT NOT NULL CHECK (phase IN ('working', 'ready', 'acknowledged', 'expired')),
    deadline INTEGER NOT NULL,
    response_box TEXT,
    PRIMARY KEY (sid, generation),
    UNIQUE (sid, operation)
) STRICT;
CREATE INDEX rotation_expiry ON rotations(phase, deadline);

-- Only a short-lived encrypted access token for the authenticated event channel.
CREATE TABLE channels (
    sid TEXT NOT NULL REFERENCES sessions(sid) ON DELETE CASCADE,
    channel TEXT NOT NULL,
    binding TEXT NOT NULL,
    epoch TEXT NOT NULL,
    token_box TEXT NOT NULL,
    expires INTEGER NOT NULL,
    PRIMARY KEY (sid, channel)
) STRICT;
CREATE INDEX channel_expiry ON channels(expires);
CREATE TABLE subscriptions (
    sid TEXT NOT NULL,
    channel TEXT NOT NULL,
    installation INTEGER NOT NULL,
    repo INTEGER NOT NULL,
    ref TEXT NOT NULL,
    PRIMARY KEY (sid, channel, installation, repo, ref),
    FOREIGN KEY (sid, channel) REFERENCES channels(sid, channel) ON DELETE CASCADE
) STRICT;
CREATE INDEX routes ON subscriptions(installation, repo, ref);

-- Raw signatures are checked before parsing. Only validated routing fields survive.
CREATE TABLE deliveries (
    registration INTEGER NOT NULL,
    delivery TEXT NOT NULL,
    digest TEXT NOT NULL,
    received INTEGER NOT NULL,
    phase TEXT NOT NULL CHECK (phase IN ('queued','retry','done')),
    installation INTEGER,
    repo INTEGER,
    ref TEXT,
    attempts INTEGER NOT NULL DEFAULT 0,
    due INTEGER NOT NULL,
    PRIMARY KEY (registration, delivery)
) STRICT;
CREATE INDEX queue ON deliveries(phase, due);
CREATE INDEX replay ON deliveries(registration, digest, received);
CREATE INDEX retention ON deliveries(received);

CREATE TABLE notifications (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    event TEXT NOT NULL UNIQUE,
    sid TEXT NOT NULL,
    channel TEXT NOT NULL,
    installation INTEGER NOT NULL,
    repo INTEGER NOT NULL,
    ref TEXT NOT NULL,
    created INTEGER NOT NULL,
    FOREIGN KEY (sid, channel, installation, repo, ref)
      REFERENCES subscriptions(sid, channel, installation, repo, ref) ON DELETE CASCADE
) STRICT;
CREATE INDEX cursor ON notifications(sid, channel, seq);
CREATE INDEX replay_expiry ON notifications(created);

PRAGMA user_version = 1;
