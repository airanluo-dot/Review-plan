-- A revocation racing a GitHub request must affect only the corresponding
-- person, installation, repository or device channel.
ALTER TABLE sessions ADD COLUMN identity_epoch INTEGER NOT NULL DEFAULT 0;

CREATE TABLE invalidations (
    scope_hash TEXT PRIMARY KEY,
    epoch INTEGER NOT NULL,
    expires INTEGER NOT NULL
) STRICT;
CREATE INDEX invalidation_expiry ON invalidations(expires);

PRAGMA user_version = 2;
