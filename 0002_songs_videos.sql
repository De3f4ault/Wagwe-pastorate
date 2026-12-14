-- =============================================================================
-- MIGRATION 0002: songs can have lyrics, a YouTube video, or both
-- Run AFTER 0001_wagwe_production.sql, in the Supabase SQL Editor.
-- Existing songs all have lyrics, so nothing breaks. One transaction: all or nothing.
-- =============================================================================
BEGIN;

ALTER TABLE wagwe.songs ADD COLUMN youtube_url wagwe.url_youtube;      -- only YouTube links are accepted
ALTER TABLE wagwe.songs ALTER COLUMN lyrics DROP NOT NULL;
ALTER TABLE wagwe.songs ADD CONSTRAINT songs_has_content CHECK (lyrics IS NOT NULL OR youtube_url IS NOT NULL);

-- Column permissions (the database lists exactly which columns each role may use)
GRANT SELECT (youtube_url) ON wagwe.songs TO anon, authenticated;
GRANT INSERT (youtube_url), UPDATE (youtube_url) ON wagwe.songs TO authenticated;

INSERT INTO wagwe.schema_migrations (version) VALUES ('0002_songs_videos');
COMMIT;
