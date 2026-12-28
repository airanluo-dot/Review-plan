-- The SSE replay budget must also bound disk, including disconnected Macs.
-- A cursor behind dropped_seq requires a HEAD check, never a partial replay.
ALTER TABLE channels ADD COLUMN dropped_seq INTEGER NOT NULL DEFAULT 0;

CREATE TRIGGER mark_replay_gap AFTER DELETE ON notifications
BEGIN
    UPDATE channels SET dropped_seq = max(dropped_seq, OLD.seq)
    WHERE sid = OLD.sid AND channel = OLD.channel;
END;

CREATE TRIGGER bound_channel_replay AFTER INSERT ON notifications
BEGIN
    DELETE FROM notifications
    WHERE sid = NEW.sid AND channel = NEW.channel AND seq <= (
        SELECT seq FROM notifications
        WHERE sid = NEW.sid AND channel = NEW.channel
        ORDER BY seq DESC LIMIT 1 OFFSET 128
    );
END;

DELETE FROM notifications WHERE seq IN (
    SELECT seq FROM (
        SELECT seq, row_number() OVER (PARTITION BY sid, channel ORDER BY seq DESC) AS ordinal
        FROM notifications
    ) WHERE ordinal > 128
);
-- Deduplication needs only the operation, its phase and body digest.
UPDATE rotations SET old_hash='' WHERE phase IN ('expired','acknowledged');
UPDATE deliveries SET installation=NULL, repo=NULL, ref=NULL WHERE phase='done';
PRAGMA user_version = 3;
