-- upgrade
-- Column operations. The columns of a table live in tables.config -> 'columns';
-- each function rewrites that list and returns the new config.

-- ── Helpers ────────────────────────────────────────────────────────────────

-- A new column entry with a fresh column_id.
CREATE FUNCTION public._build_column_dict(p_name text, p_type text, p_options jsonb) RETURNS jsonb
    LANGUAGE sql
    AS $$
    SELECT jsonb_build_object(
        'column_id', gen_random_uuid()::TEXT,
        'name',      p_name,
        'type',      p_type,
        'options',   COALESCE(p_options, '{}'::JSONB)
    );
$$;

REVOKE ALL ON FUNCTION public._build_column_dict(text, text, jsonb) FROM public;
GRANT EXECUTE ON FUNCTION public._build_column_dict(text, text, jsonb) TO app, mgr;

-- True when every column type is one of text, int, double, strings, blob.
CREATE FUNCTION public._column_types_are_storage(p_columns jsonb) RETURNS boolean
    LANGUAGE sql IMMUTABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
    SELECT NOT EXISTS (
        SELECT 1
        FROM jsonb_array_elements(coalesce(p_columns, '[]'::JSONB)) AS column_data
        WHERE coalesce(column_data ->> 'type', '') NOT IN ('text', 'int', 'double', 'strings', 'blob')
    );
$$;

REVOKE ALL ON FUNCTION public._column_types_are_storage(jsonb) FROM public;
GRANT EXECUTE ON FUNCTION public._column_types_are_storage(jsonb) TO app, mgr;

-- Raises unless the table belongs to the workspace.
CREATE FUNCTION public._require_table_in_workspace(
    p_workspace_id uuid,
    p_table_id bigint
) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM   public.tables
        WHERE  table_id     = p_table_id
        AND    workspace_id = p_workspace_id
    ) THEN
        RAISE EXCEPTION 'table not found: %, %', p_workspace_id, p_table_id;
    END IF;
END;
$$;

REVOKE ALL ON FUNCTION public._require_table_in_workspace(uuid, bigint) FROM public;
GRANT EXECUTE ON FUNCTION public._require_table_in_workspace(uuid, bigint) TO app, mgr;

-- ── Add, change, reorder, delete ───────────────────────────────────────────

CREATE FUNCTION public.add_column(
    p_workspace_id uuid,
    p_table_id bigint,
    p_name text,
    p_type text,
    p_options jsonb,
    p_by uuid
) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_columns JSONB;
    v_new_col JSONB;
    v_new_cfg JSONB;
BEGIN
    SELECT config -> 'columns' INTO v_columns
    FROM public.tables WHERE workspace_id = p_workspace_id AND table_id = p_table_id;
    IF v_columns IS NULL THEN
        RAISE EXCEPTION 'table not found: %, %', p_workspace_id, p_table_id;
    END IF;

    v_new_col := _build_column_dict(p_name, p_type, p_options);
    IF NOT public._column_types_are_storage(jsonb_build_array(v_new_col)) THEN
        RAISE EXCEPTION 'unknown column type: % (text, int, double, strings, blob)', p_type
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF NOT public._column_names_are_unique(v_columns || v_new_col) THEN
        RAISE EXCEPTION 'duplicate normalized column name' USING ERRCODE = 'unique_violation';
    END IF;

    UPDATE public.tables
    SET config = jsonb_set(config, '{columns}', coalesce(config -> 'columns', '[]'::JSONB) || v_new_col),
        updated_by = p_by, updated_at = now()
    WHERE workspace_id = p_workspace_id AND table_id = p_table_id
    RETURNING config INTO v_new_cfg;

    RETURN v_new_cfg;
END;
$$;

GRANT EXECUTE ON FUNCTION public.add_column(uuid, bigint, text, text, jsonb, uuid) TO app, mgr;

-- Merge p_patch into one column. A type change is refused while stored
-- values do not fit the new type, and drops the index built for the old one.
CREATE FUNCTION public.update_column(
    p_workspace_id uuid,
    p_table_id bigint,
    p_column_id text,
    p_patch jsonb,
    p_by uuid
) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_old_columns JSONB;
    v_new_columns JSONB;
    v_found       BOOLEAN := FALSE;
    v_new_cfg     JSONB;
    v_old_type    TEXT;
    v_bad         BIGINT;
BEGIN
    SELECT config -> 'columns'
    INTO   v_old_columns
    FROM   public.tables
    WHERE  workspace_id = p_workspace_id
    AND    table_id     = p_table_id
    -- The rows trigger reads this row FOR KEY SHARE, so no write slips past the check.
    FOR UPDATE;

    IF v_old_columns IS NULL THEN
        RAISE EXCEPTION 'table not found: %, %',
            p_workspace_id, p_table_id;
    END IF;

    SELECT jsonb_agg(
        CASE
            WHEN c ->> 'column_id' = p_column_id
                THEN c || p_patch
            ELSE c
        END
    ),
    bool_or(c ->> 'column_id' = p_column_id)
    INTO v_new_columns, v_found
    FROM jsonb_array_elements(v_old_columns) AS c;

    IF NOT v_found THEN
        RAISE EXCEPTION 'column not found: %', p_column_id;
    END IF;

    -- Only the patched column: a table may still hold columns not yet converted.
    IF p_patch ? 'type'
       AND NOT public._column_types_are_storage(jsonb_build_array(jsonb_build_object('type', p_patch ->> 'type'))) THEN
        RAISE EXCEPTION 'unknown column type: % (text, int, double, strings, blob)', p_patch ->> 'type'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    SELECT c ->> 'type'
    INTO   v_old_type
    FROM   jsonb_array_elements(v_old_columns) AS c
    WHERE  c ->> 'column_id' = p_column_id;

    IF p_patch ? 'type' AND p_patch ->> 'type' IS DISTINCT FROM v_old_type THEN
        SELECT count(*)
        INTO   v_bad
        FROM   public.rows
        WHERE  table_id = p_table_id
        AND    NOT public._column_value_fits(p_patch ->> 'type', row_data -> p_column_id);

        IF v_bad > 0 THEN
            RAISE EXCEPTION 'cannot change type to %: % stored value(s) do not fit it',
                p_patch ->> 'type', v_bad
                USING ERRCODE = 'invalid_parameter_value';
        END IF;

        -- An index built for the old type must not outlive it.
        IF to_regclass('public.' || quote_ident(public._build_rd_idx_name(p_workspace_id, p_table_id, p_column_id)))
               IS NOT NULL
           OR to_regclass('public.' || quote_ident(public._build_rd_idx_name(p_table_id, p_column_id)))
               IS NOT NULL THEN
            PERFORM public.drop_row_data_index(
                p_workspace_id,
                public._build_rd_idx_name(p_workspace_id, p_table_id, p_column_id),
                p_table_id,
                p_column_id
            );
        END IF;
    END IF;

    IF NOT public._column_names_are_unique(v_new_columns) THEN
        RAISE EXCEPTION 'duplicate normalized column name'
            USING ERRCODE = 'unique_violation';
    END IF;

    UPDATE public.tables
    SET    config     = jsonb_set(
               config, '{columns}', v_new_columns
           ),
           updated_by = p_by,
           updated_at = now()
    WHERE  workspace_id = p_workspace_id
    AND    table_id     = p_table_id
    RETURNING config INTO v_new_cfg;

    RETURN v_new_cfg;
END;
$$;

GRANT EXECUTE ON FUNCTION public.update_column(uuid, bigint, text, jsonb, uuid) TO app, mgr;

-- p_order must list every column_id exactly once.
CREATE FUNCTION public.update_col_order(
    p_workspace_id uuid,
    p_table_id bigint,
    p_order jsonb,
    p_by uuid
) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_order_arr   TEXT[];
    v_old_columns JSONB;
    v_new_columns JSONB;
    v_new_cfg     JSONB;
BEGIN
    SELECT ARRAY(
        SELECT jsonb_array_elements_text(p_order)
    ) INTO v_order_arr;

    PERFORM 1
    FROM public.tables
    WHERE workspace_id = p_workspace_id AND table_id = p_table_id
    FOR NO KEY UPDATE;

    SELECT config -> 'columns'
    INTO   v_old_columns
    FROM   public.tables
    WHERE  workspace_id = p_workspace_id
    AND    table_id     = p_table_id;

    IF v_old_columns IS NULL THEN
        RAISE EXCEPTION 'table not found: %, %',
            p_workspace_id, p_table_id;
    END IF;

    -- Same length and every column listed: the list is a permutation.
    IF cardinality(v_order_arr) <> jsonb_array_length(v_old_columns)
        OR EXISTS (
            SELECT 1
            FROM jsonb_array_elements(v_old_columns) AS c
            WHERE (c ->> 'column_id' = ANY(v_order_arr)) IS NOT TRUE
        )
    THEN
        RAISE EXCEPTION 'col_order must list every column exactly once'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    SELECT jsonb_agg(
        c ORDER BY array_position(
            v_order_arr, c ->> 'column_id'
        )
    )
    INTO   v_new_columns
    FROM   jsonb_array_elements(v_old_columns) AS c;

    UPDATE public.tables
    SET    config     = jsonb_set(
               config, '{columns}',
               coalesce(v_new_columns, '[]'::JSONB)
           ),
           updated_by = p_by,
           updated_at = now()
    WHERE  workspace_id = p_workspace_id
    AND    table_id     = p_table_id
    RETURNING config INTO v_new_cfg;

    RETURN v_new_cfg;
END;
$$;

GRANT EXECUTE ON FUNCTION public.update_col_order(uuid, bigint, jsonb, uuid) TO app, mgr;

-- Removes the column and its index. Cell values stay in row_data.
CREATE FUNCTION public.delete_column(
    p_workspace_id uuid,
    p_table_id bigint,
    p_column_id text,
    p_by uuid
) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_old_columns JSONB;
    v_new_columns JSONB;
    v_new_cfg     JSONB;
    v_idx_name    TEXT;
BEGIN
    PERFORM 1
    FROM public.tables
    WHERE workspace_id = p_workspace_id AND table_id = p_table_id
    FOR NO KEY UPDATE;

    SELECT config -> 'columns' INTO v_old_columns
    FROM public.tables
    WHERE workspace_id = p_workspace_id AND table_id = p_table_id;
    IF v_old_columns IS NULL THEN
        RAISE EXCEPTION 'table not found: %, %', p_workspace_id, p_table_id;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM jsonb_array_elements(v_old_columns) AS column_data
        WHERE column_data ->> 'column_id' = p_column_id
    ) THEN
        RAISE EXCEPTION 'column not found: %', p_column_id;
    END IF;

    v_idx_name := public._build_rd_idx_name(p_workspace_id, p_table_id, p_column_id);
    PERFORM public.drop_row_data_index(
        p_workspace_id, v_idx_name, p_table_id, p_column_id
    );

    SELECT coalesce(jsonb_agg(column_data), '[]'::JSONB) INTO v_new_columns
    FROM jsonb_array_elements(v_old_columns) AS column_data
    WHERE column_data ->> 'column_id' <> p_column_id;
    UPDATE public.tables
    SET config = jsonb_set(config, '{columns}', v_new_columns),
        updated_by = p_by, updated_at = now()
    WHERE workspace_id = p_workspace_id AND table_id = p_table_id
    RETURNING config INTO v_new_cfg;
    RETURN v_new_cfg;
END;
$$;

GRANT EXECUTE ON FUNCTION public.delete_column(uuid, bigint, text, uuid) TO app, mgr;
