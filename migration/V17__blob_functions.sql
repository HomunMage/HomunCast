-- upgrade
-- Blob cells. A blob column's value is file metadata; the file itself is in
-- the object store under <workspace>/<table>/rows/<row>/blobs/<column>/<id>.
-- Tables and the cleanup trigger are in V9.

-- Record an uploaded object for a blob cell and put it on the cleanup
-- queue. Needs write permission on the workspace.
CREATE FUNCTION public.register_blob_object(
    p_workspace_id uuid,
    p_table_id bigint,
    p_row_id bigint,
    p_column_id text,
    p_object_key text
) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $_$
DECLARE
    v_base TEXT;
BEGIN
    IF p_workspace_id NOT IN (
        SELECT public.current_user_workspaces('write')
    ) THEN
        RAISE EXCEPTION 'workspace write permission required'
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.rows AS r
        JOIN public.tables AS t ON t.table_id = r.table_id
        CROSS JOIN LATERAL jsonb_array_elements(t.config -> 'columns') AS c
        WHERE t.workspace_id = p_workspace_id AND r.table_id = p_table_id
          AND r.row_id = p_row_id AND c ->> 'column_id' = p_column_id
          AND c ->> 'type' = 'blob'
    ) THEN
        RAISE EXCEPTION 'blob cell not found'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    v_base := concat(p_workspace_id, '/', p_table_id, '/rows/',
                     p_row_id, '/blobs/', p_column_id, '/');
    IF left(p_object_key, length(v_base)) IS DISTINCT FROM v_base
       OR substring(p_object_key FROM length(v_base) + 1)
          !~ '^([.]pending/)?[0-9a-f]{32}$' THEN
        RAISE EXCEPTION 'invalid blob object key'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    INSERT INTO private.blob_objects
        (object_key, table_id, row_id, column_id)
    VALUES (p_object_key, p_table_id, p_row_id, p_column_id);
    INSERT INTO private.blob_cleanup_queue (object_key) VALUES (p_object_key);
END;
$_$;

GRANT EXECUTE ON FUNCTION public.register_blob_object(uuid, bigint, bigint, text, text) TO app;

-- Whether the object is registered for that cell, in a workspace the caller may read.
CREATE FUNCTION public.blob_object_belongs_to_cell(
    p_object_key text,
    p_workspace_id uuid,
    p_table_id bigint,
    p_row_id bigint,
    p_column_id text
) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
    SELECT p_workspace_id IN (
        SELECT public.current_user_workspaces('read')
    ) AND EXISTS (
        SELECT 1
        FROM   private.blob_objects AS owned
        JOIN   public.tables AS parent
               ON parent.table_id = owned.table_id
        WHERE  owned.object_key = p_object_key
        AND    owned.table_id   = p_table_id
        AND    owned.row_id     = p_row_id
        AND    owned.column_id  = p_column_id
        AND    parent.workspace_id = p_workspace_id
    );
$$;

GRANT EXECUTE ON FUNCTION public.blob_object_belongs_to_cell(text, uuid, bigint, bigint, text) TO app;

-- Write file metadata into a blob cell. The only way to write a blob column.
CREATE FUNCTION public.update_blob_cell(
    p_workspace_id uuid,
    p_table_id bigint,
    p_row_id bigint,
    p_column_id text,
    p_metadata jsonb
) RETURNS public.rows
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_by      UUID;
    v_columns JSONB;
    v_row     public.rows;
BEGIN
    v_by := (nullif(current_setting('app.current_user_id', TRUE), ''))::UUID;

    IF jsonb_typeof(p_metadata) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'blob metadata must be a JSON object'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    SELECT config -> 'columns'
    INTO   v_columns
    FROM   public.tables
    WHERE  workspace_id = p_workspace_id
    AND    table_id     = p_table_id;

    IF v_columns IS NULL THEN
        RAISE EXCEPTION 'table not found: %, %', p_workspace_id, p_table_id;
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM jsonb_array_elements(v_columns) AS column_data
        WHERE column_data ->> 'column_id' = p_column_id
        AND   column_data ->> 'type' = 'blob'
    ) THEN
        RAISE EXCEPTION 'blob column not found: %', p_column_id
            USING ERRCODE = 'check_violation';
    END IF;

    UPDATE public.rows
    SET    row_data   = jsonb_set(row_data, ARRAY[p_column_id], p_metadata, TRUE),
           updated_by = v_by,
           updated_at = now()
    WHERE  table_id = p_table_id
    AND    row_id   = p_row_id
    RETURNING * INTO v_row;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'row not found: %, %, %',
            p_workspace_id, p_table_id, p_row_id;
    END IF;

    RETURN v_row;
END;
$$;

GRANT EXECUTE ON FUNCTION public.update_blob_cell(uuid, bigint, bigint, text, jsonb) TO app;
