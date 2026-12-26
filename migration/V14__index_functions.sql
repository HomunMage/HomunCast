-- upgrade
-- Per-column indexes on public.rows. row_data is JSONB keyed by column_id;
-- a partial index per (table, column) lets the planner serve filters on
-- that column. text and int columns get a btree, strings a GIN.
--
-- SECURITY DEFINER: callers have no DDL rights, but creating and dropping
-- an index is DDL. The functions run as their owner.

-- ── Index names ────────────────────────────────────────────────────────────

-- idx_rd_<12 hex of workspace_id>_<table_id>_<12 hex of column_id>
CREATE FUNCTION public._build_rd_idx_name(
    p_workspace_id uuid,
    p_table_id bigint,
    p_column_id text
) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
    SELECT 'idx_rd_'
        || left(replace(p_workspace_id::TEXT, '-', ''), 12)
        || '_'
        || p_table_id::TEXT
        || '_'
        || left(replace(p_column_id, '-', ''), 12);
$$;

GRANT EXECUTE ON FUNCTION public._build_rd_idx_name(uuid, bigint, text) TO app, mgr;

-- The older name without the workspace part. Still dropped when found.
CREATE FUNCTION public._build_rd_idx_name(p_table_id bigint, p_column_id text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
    SELECT 'idx_rd_'
        || p_table_id::TEXT
        || '_'
        || left(replace(p_column_id, '-', ''), 12);
$$;

-- ── Create, drop, list ─────────────────────────────────────────────────────

-- Creates the index after checking the name and the column. No permission check of its own.
CREATE FUNCTION public._create_row_data_index_unchecked(
    p_workspace_id uuid,
    p_idx_name text,
    p_table_id bigint,
    p_column_id text,
    p_col_type text
) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $_$
BEGIN
    IF p_idx_name <> public._build_rd_idx_name(
        p_workspace_id, p_table_id, p_column_id
    ) THEN
        RAISE EXCEPTION 'invalid row-data index name'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF p_col_type NOT IN ('text', 'int', 'strings') THEN
        RAISE EXCEPTION 'only text, int and strings columns take a per-column index, got %', p_col_type
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF NOT EXISTS (
        SELECT 1
        FROM public.tables AS table_data
        CROSS JOIN LATERAL jsonb_array_elements(
            table_data.config -> 'columns'
        ) AS column_data
        WHERE table_data.workspace_id = p_workspace_id
          AND table_data.table_id = p_table_id
          AND column_data ->> 'column_id' = p_column_id
          AND column_data ->> 'type' = p_col_type
    ) THEN
        RAISE EXCEPTION 'indexed column not found: %', p_column_id
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    IF p_col_type = 'int' THEN
        EXECUTE format(
            'CREATE INDEX IF NOT EXISTS %I ON public.rows '
            'USING btree ((CASE WHEN (row_data ->> %L) ~ ''^-?[0-9]+$'' '
            'THEN (row_data ->> %L)::BIGINT ELSE NULL END)) '
            'WHERE table_id = %L',
            p_idx_name, p_column_id, p_column_id, p_table_id
        );
    ELSIF p_col_type = 'text' THEN
        EXECUTE format(
            'CREATE INDEX IF NOT EXISTS %I ON public.rows '
            'USING btree ((row_data ->> %L)) WHERE table_id = %L',
            p_idx_name, p_column_id, p_table_id
        );
    ELSE
        EXECUTE format(
            'CREATE INDEX IF NOT EXISTS %I ON public.rows '
            'USING gin ((row_data -> %L)) WHERE table_id = %L',
            p_idx_name, p_column_id, p_table_id
        );
    END IF;
END;
$_$;

REVOKE ALL ON FUNCTION public._create_row_data_index_unchecked(uuid, text, bigint, text, text) FROM public;

-- Needs write permission on the workspace.
CREATE FUNCTION public.create_row_data_index(
    p_workspace_id uuid,
    p_idx_name text,
    p_table_id bigint,
    p_column_id text,
    p_col_type text
) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_user_id UUID;
BEGIN
    v_user_id := (nullif(current_setting('app.current_user_id', TRUE), ''))::UUID;
    IF v_user_id IS NULL
        OR NOT public.check_workspace_permission(p_workspace_id, v_user_id, 'write')
    THEN
        RAISE EXCEPTION 'write permission required for workspace %', p_workspace_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;

    PERFORM public._create_row_data_index_unchecked(
        p_workspace_id, p_idx_name, p_table_id, p_column_id, p_col_type
    );
END;
$$;

GRANT EXECUTE ON FUNCTION public.create_row_data_index(uuid, text, bigint, text, text) TO app;

-- Needs write permission on the workspace. Drops the index under both names.
CREATE FUNCTION public.drop_row_data_index(
    p_workspace_id uuid,
    p_idx_name text,
    p_table_id bigint,
    p_column_id text
) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_user_id       UUID;
    v_legacy_idx_name TEXT;
BEGIN
    v_user_id := (nullif(current_setting('app.current_user_id', TRUE), ''))::UUID;
    IF v_user_id IS NULL
        OR NOT public.check_workspace_permission(p_workspace_id, v_user_id, 'write')
    THEN
        RAISE EXCEPTION 'write permission required for workspace %', p_workspace_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF p_idx_name <> public._build_rd_idx_name(
        p_workspace_id, p_table_id, p_column_id
    ) THEN
        RAISE EXCEPTION 'invalid row-data index name'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    v_legacy_idx_name := public._build_rd_idx_name(p_table_id, p_column_id);
    EXECUTE format('DROP INDEX IF EXISTS public.%I', p_idx_name);
    EXECUTE format('DROP INDEX IF EXISTS public.%I', v_legacy_idx_name);
END;
$$;

GRANT EXECUTE ON FUNCTION public.drop_row_data_index(uuid, text, bigint, text) TO app;

-- Name, method and size of a table's per-column indexes. Needs read permission.
CREATE FUNCTION public.list_row_data_indexes(
    p_workspace_id uuid,
    p_table_id bigint
) RETURNS TABLE(index_name text, method text, size_bytes bigint)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_user_id UUID;
    v_prefix  TEXT;
BEGIN
    v_user_id := (nullif(current_setting('app.current_user_id', TRUE), ''))::UUID;
    IF v_user_id IS NULL
        OR NOT public.check_workspace_permission(p_workspace_id, v_user_id, 'read')
    THEN
        RAISE EXCEPTION 'read permission required for workspace %', p_workspace_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;

    v_prefix := 'idx_rd_' || left(replace(p_workspace_id::TEXT, '-', ''), 12) || '_' || p_table_id::TEXT || '_';
    RETURN QUERY
    SELECT c.relname::TEXT, am.amname::TEXT, pg_relation_size(c.oid)
    FROM pg_class AS c
    JOIN pg_index AS ix ON ix.indexrelid = c.oid
    JOIN pg_am AS am ON am.oid = c.relam
    WHERE ix.indrelid = 'public.rows'::regclass
      AND starts_with(c.relname::TEXT, v_prefix)
    ORDER BY c.relname;
END;
$$;

REVOKE ALL ON FUNCTION public.list_row_data_indexes(uuid, bigint) FROM public;
GRANT EXECUTE ON FUNCTION public.list_row_data_indexes(uuid, bigint) TO app;

-- Drop per-column indexes whose table is gone. Returns how many were dropped.
CREATE FUNCTION public.drop_orphan_row_indexes(p_limit integer DEFAULT 100) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_index TEXT;
    v_count INTEGER := 0;
BEGIN
    FOR v_index IN
        SELECT c.relname
        FROM pg_index AS ix
        JOIN pg_class AS c ON c.oid = ix.indexrelid
        CROSS JOIN LATERAL (
            SELECT substring(pg_get_expr(ix.indpred, ix.indrelid) FROM 'table_id = ''?([0-9]+)') AS table_id
        ) AS pred
        WHERE ix.indrelid = 'public.rows'::regclass
          AND starts_with(c.relname::TEXT, 'idx_rd_')
          AND pred.table_id IS NOT NULL
          AND NOT EXISTS (
              SELECT 1 FROM public.tables AS t WHERE t.table_id = pred.table_id::BIGINT
          )
        LIMIT p_limit
    LOOP
        EXECUTE format('DROP INDEX IF EXISTS public.%I', v_index);
        v_count := v_count + 1;
    END LOOP;
    RETURN v_count;
END;
$$;

REVOKE ALL ON FUNCTION public.drop_orphan_row_indexes(integer) FROM public;
GRANT EXECUTE ON FUNCTION public.drop_orphan_row_indexes(integer) TO mgr;

-- ── Kept from LatticeCast, not called by anything here ─────────────────────

CREATE FUNCTION public.immutable_iso_to_ts(p_iso text) RETURNS timestamp without time zone
    LANGUAGE sql IMMUTABLE STRICT
    AS $$
    SELECT p_iso::TIMESTAMP;
$$;

REVOKE ALL ON FUNCTION public.immutable_iso_to_ts(text) FROM public;
GRANT EXECUTE ON FUNCTION public.immutable_iso_to_ts(text) TO app, mgr;
