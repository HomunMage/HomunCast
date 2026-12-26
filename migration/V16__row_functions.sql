-- upgrade
-- Row writes and the row query used by the backend.

-- Shared check for row writes: the data is a JSON object, the table exists,
-- and no blob column is written directly. Returns the table's columns.
CREATE FUNCTION public._validate_row_data_mutation(
    p_workspace_id uuid,
    p_table_id bigint,
    p_data jsonb
) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_columns JSONB;
BEGIN
    IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'row data must be a JSON object'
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

    IF EXISTS (
        SELECT 1
        FROM jsonb_array_elements(v_columns) AS column_data
        INNER JOIN jsonb_object_keys(p_data) AS data_column_id
            ON data_column_id = column_data ->> 'column_id'
        WHERE column_data ->> 'type' = 'blob'
    ) THEN
        RAISE EXCEPTION 'blob column values must use update_blob_cell'
            USING ERRCODE = 'check_violation';
    END IF;

    RETURN v_columns;
END;
$$;

GRANT EXECUTE ON FUNCTION public._validate_row_data_mutation(uuid, bigint, jsonb) TO app;

-- Merge p_patch into the row's data.
CREATE FUNCTION public.patch_row_data(
    p_workspace_id uuid,
    p_table_id bigint,
    p_row_id bigint,
    p_patch jsonb
) RETURNS public.rows
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_by      UUID;
    v_columns JSONB;
    v_row     public.rows;
BEGIN
    v_columns := public._validate_row_data_mutation(
        p_workspace_id, p_table_id, p_patch
    );
    v_by := (nullif(current_setting('app.current_user_id', TRUE), ''))::UUID;

    UPDATE public.rows
    SET    row_data   = row_data || p_patch,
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

GRANT EXECUTE ON FUNCTION public.patch_row_data(uuid, bigint, bigint, jsonb) TO app;

-- Replace the row's data, keeping its blob cells.
CREATE FUNCTION public.put_row_data(
    p_workspace_id uuid,
    p_table_id bigint,
    p_row_id bigint,
    p_data jsonb
) RETURNS public.rows
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_by         UUID;
    v_columns    JSONB;
    v_current    public.rows;
    v_blob_cells JSONB;
    v_row        public.rows;
BEGIN
    v_columns := public._validate_row_data_mutation(
        p_workspace_id, p_table_id, p_data
    );
    v_by := (nullif(current_setting('app.current_user_id', TRUE), ''))::UUID;

    SELECT *
    INTO   v_current
    FROM   public.rows
    WHERE  table_id = p_table_id
    AND    row_id   = p_row_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'row not found: %, %, %',
            p_workspace_id, p_table_id, p_row_id;
    END IF;

    SELECT coalesce(
        jsonb_object_agg(
            column_data ->> 'column_id',
            v_current.row_data -> (column_data ->> 'column_id')
        ),
        '{}'::JSONB
    )
    INTO v_blob_cells
    FROM jsonb_array_elements(v_columns) AS column_data
    WHERE column_data ->> 'type' = 'blob'
    AND   v_current.row_data ? (column_data ->> 'column_id');

    UPDATE public.rows
    SET    row_data   = v_blob_cells || p_data,
           updated_by = v_by,
           updated_at = now()
    WHERE  table_id = p_table_id
    AND    row_id   = p_row_id
    RETURNING * INTO v_row;

    RETURN v_row;
END;
$$;

GRANT EXECUTE ON FUNCTION public.put_row_data(uuid, bigint, bigint, jsonb) TO app;

-- Read rows of the given tables, or of every table in the given workspaces,
-- with a filter, a sort column and optional paging. Returns one JSON
-- document. Runs with the caller's rights, so the rows policies apply.
CREATE FUNCTION public.query_rows(
    p_table_ids bigint[] DEFAULT NULL::bigint[],
    p_workspace_ids uuid[] DEFAULT NULL::uuid[],
    p_page integer DEFAULT NULL::integer,
    p_page_size integer DEFAULT NULL::integer,
    p_sort_by text DEFAULT 'row_id'::text,
    p_desc boolean DEFAULT TRUE,
    p_filter_json jsonb DEFAULT '{}'::jsonb,
    p_include_total boolean DEFAULT FALSE
) RETURNS jsonb
    LANGUAGE plpgsql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $_$
DECLARE
    v_source      TEXT;
    v_filter      JSONB;
    v_sort        TEXT;
    v_array_sort  TEXT;
    v_direction   TEXT;
    v_query       TEXT;
    v_limit       BIGINT;
    v_offset      BIGINT;
    v_page        INTEGER;
    v_items       JSONB;
    v_has_more    BOOLEAN := FALSE;
    v_total       BIGINT;
    v_total_pages BIGINT;
BEGIN
    IF p_table_ids IS NOT NULL AND p_workspace_ids IS NOT NULL THEN
        RAISE EXCEPTION 'provide table_ids or workspace_ids, not both'
            USING ERRCODE = '22023';
    END IF;

    IF p_table_ids IS NOT NULL THEN
        IF COALESCE(array_ndims(p_table_ids), 0) <> 1
           OR array_position(p_table_ids, NULL) IS NOT NULL
           OR EXISTS (SELECT 1 FROM unnest(p_table_ids) AS id WHERE id <= 0)
        THEN
            RAISE EXCEPTION 'table_ids must be a list of positive ids'
                USING ERRCODE = '22023';
        END IF;
        v_source := 'FROM public.rows AS r '
                 || 'WHERE r.table_id = ANY($1)';
    ELSIF p_workspace_ids IS NOT NULL THEN
        IF COALESCE(array_ndims(p_workspace_ids), 0) <> 1
           OR array_position(p_workspace_ids, NULL) IS NOT NULL
        THEN
            RAISE EXCEPTION 'workspace_ids must be a list of ids'
                USING ERRCODE = '22023';
        END IF;
        v_source := 'FROM public.rows AS r '
                 || 'JOIN public.tables AS t ON t.table_id = r.table_id '
                 || 'WHERE t.workspace_id = ANY($2)';
    ELSE
        -- No source: every row the caller's RLS identity may read.
        v_source := 'FROM public.rows AS r WHERE TRUE';
    END IF;

    IF p_page_size IS NULL THEN
        IF p_page IS NOT NULL THEN
            RAISE EXCEPTION 'page requires page_size'
                USING ERRCODE = '22023';
        END IF;
    ELSIF p_page_size < 1 THEN
        RAISE EXCEPTION 'page_size must be at least 1'
            USING ERRCODE = '22023';
    END IF;

    v_page := CASE WHEN p_page_size IS NULL THEN NULL
                   ELSE COALESCE(p_page, 1) END;
    IF v_page IS NOT NULL AND v_page < 1 THEN
        RAISE EXCEPTION 'page must be at least 1'
            USING ERRCODE = '22023';
    END IF;

    IF p_sort_by IS NULL OR p_sort_by NOT IN
       ('row_id', 'table_id', 'created_at', 'updated_at')
    THEN
        RAISE EXCEPTION 'invalid sort_by'
            USING ERRCODE = '22023';
    END IF;

    v_filter := COALESCE(p_filter_json, '{}'::JSONB);
    IF jsonb_typeof(v_filter) <> 'object' THEN
        RAISE EXCEPTION 'filter_json must be a JSON object'
            USING ERRCODE = '22023';
    END IF;
    IF v_filter <> '{}'::JSONB THEN
        v_source := v_source || ' AND r.row_data @> $3';
    END IF;

    v_direction := CASE WHEN COALESCE(p_desc, TRUE)
                        THEN 'DESC' ELSE 'ASC' END;
    -- Only a validated column identifier and a fixed direction enter SQL.
    v_sort := format('r.%I %s, r.table_id %s, r.row_id %s',
                     p_sort_by, v_direction, v_direction, v_direction);
    v_array_sort := format('q.%I %s, q.table_id %s, q.row_id %s',
                           p_sort_by, v_direction, v_direction, v_direction);

    IF p_page_size IS NOT NULL THEN
        v_limit := p_page_size::BIGINT + 1;
        v_offset := (v_page::BIGINT - 1) * p_page_size;
    END IF;

    v_query := 'SELECT COALESCE('
            || 'jsonb_agg(to_jsonb(q) ORDER BY ' || v_array_sort || '), '
            || '''[]''::JSONB) '
            || 'FROM (SELECT r.* ' || v_source
            || ' ORDER BY ' || v_sort;
    IF p_page_size IS NOT NULL THEN
        v_query := v_query || ' LIMIT $4 OFFSET $5';
    END IF;
    v_query := v_query || ') AS q';

    EXECUTE v_query INTO v_items
        USING p_table_ids, p_workspace_ids, v_filter, v_limit, v_offset;

    IF p_page_size IS NOT NULL
       AND jsonb_array_length(v_items) > p_page_size
    THEN
        v_has_more := TRUE;
        v_items := v_items - p_page_size;
    END IF;

    IF COALESCE(p_include_total, FALSE) THEN
        IF p_page_size IS NULL THEN
            v_total := jsonb_array_length(v_items);
        ELSE
            EXECUTE 'SELECT count(*) ' || v_source INTO v_total
                USING p_table_ids, p_workspace_ids, v_filter;
            v_total_pages := ceiling(v_total::NUMERIC / p_page_size);
        END IF;
    END IF;

    RETURN jsonb_build_object(
        'items',       v_items,
        'page',        v_page,
        'page_size',   p_page_size,
        'has_more',    v_has_more,
        'total',       v_total,
        'total_pages', v_total_pages
    );
END;
$_$;

REVOKE ALL ON FUNCTION public.query_rows(bigint[], uuid[], integer, integer, text, boolean, jsonb, boolean) FROM public;
GRANT EXECUTE ON FUNCTION public.query_rows(bigint[], uuid[], integer, integer, text, boolean, jsonb, boolean) TO app;
