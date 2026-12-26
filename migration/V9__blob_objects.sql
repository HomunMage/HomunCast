-- upgrade
-- Files stored in the object store for blob cells.
--   blob_objects:       which object key belongs to which cell, and whether
--                       the cell's row_data points at it (is_referenced).
--   blob_cleanup_queue: object keys the cleanup worker has to look at.
-- The functions that register and attach files are in V17.

CREATE TABLE private.blob_objects (
    object_key text CONSTRAINT blob_objects_object_key_not_null1 NOT NULL,
    table_id bigint CONSTRAINT blob_objects_table_id_not_null1 NOT NULL,
    row_id bigint CONSTRAINT blob_objects_row_id_not_null1 NOT NULL,
    column_id text CONSTRAINT blob_objects_column_id_not_null1 NOT NULL,
    is_referenced boolean DEFAULT FALSE,
    CONSTRAINT blob_objects_pkey PRIMARY KEY (object_key),
    CONSTRAINT blob_objects_row_fkey FOREIGN KEY (table_id, row_id)
        REFERENCES public.rows(table_id, row_id) ON DELETE CASCADE
);

GRANT SELECT, DELETE ON TABLE private.blob_objects TO mgr;

CREATE TABLE private.blob_cleanup_queue (
    object_key text NOT NULL,
    queued_at timestamp with time zone DEFAULT current_timestamp NOT NULL,
    CONSTRAINT blob_cleanup_queue_pkey PRIMARY KEY (object_key)
);

GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE private.blob_cleanup_queue TO mgr;

-- ── Files a row no longer points at ────────────────────────────────────────

-- When row_data changes or the row is deleted: mark the objects the row now
-- points at as referenced, mark the ones it stopped pointing at as not
-- referenced, and queue those for cleanup.
CREATE FUNCTION private.queue_retired_blob_objects() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_data JSONB;
BEGIN
    v_data := CASE WHEN TG_OP = 'DELETE' THEN '{}'::JSONB ELSE NEW.row_data END;

    IF TG_OP = 'UPDATE' THEN
        UPDATE private.blob_objects AS owned
        SET is_referenced = TRUE
        FROM jsonb_each(NEW.row_data) AS cell
        WHERE owned.object_key = cell.value ->> 'key'
          AND owned.table_id = NEW.table_id
          AND owned.row_id = NEW.row_id
          AND owned.column_id = cell.key
          AND owned.is_referenced IS DISTINCT FROM TRUE;
    END IF;

    UPDATE private.blob_objects AS owned
    SET is_referenced = FALSE
    FROM jsonb_each(OLD.row_data) AS cell
    WHERE owned.object_key = cell.value ->> 'key'
      AND owned.table_id = OLD.table_id
      AND owned.row_id = OLD.row_id
      AND owned.column_id = cell.key
      AND (v_data -> cell.key ->> 'key') IS DISTINCT FROM owned.object_key;

    INSERT INTO private.blob_cleanup_queue (object_key)
    SELECT owned.object_key
    FROM private.blob_objects AS owned
    JOIN LATERAL jsonb_each(OLD.row_data) AS cell
      ON cell.value ->> 'key' = owned.object_key
    WHERE owned.table_id = OLD.table_id
      AND owned.row_id = OLD.row_id
      AND owned.column_id = cell.key
      AND (v_data -> cell.key ->> 'key') IS DISTINCT FROM owned.object_key
    ON CONFLICT (object_key) DO NOTHING;

    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$$;

REVOKE ALL ON FUNCTION private.queue_retired_blob_objects() FROM public;

CREATE TRIGGER trg_rows_retire_blobs
BEFORE DELETE OR UPDATE OF row_data ON public.rows
FOR EACH ROW EXECUTE FUNCTION private.queue_retired_blob_objects();
