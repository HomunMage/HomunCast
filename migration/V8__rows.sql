-- upgrade
-- Row storage. row_data is JSONB keyed by column_id. row_id counts up per
-- table and is set by a BEFORE INSERT trigger. Per-column indexes are added
-- by public.create_row_data_index (V14).

CREATE TABLE public.rows (
    table_id bigint CONSTRAINT rows_table_id_not_null1 NOT NULL,
    row_id bigint DEFAULT 0 CONSTRAINT rows_row_id_not_null1 NOT NULL,
    row_data jsonb DEFAULT '{}'::jsonb CONSTRAINT rows_row_data_not_null1 NOT NULL,
    created_by uuid,
    updated_by uuid,
    created_at timestamp with time zone DEFAULT now() CONSTRAINT rows_created_at_not_null1 NOT NULL,
    updated_at timestamp with time zone DEFAULT now() CONSTRAINT rows_updated_at_not_null1 NOT NULL,
    CONSTRAINT rows_pkey PRIMARY KEY (table_id, row_id),
    CONSTRAINT rows_table_fkey FOREIGN KEY (table_id) REFERENCES public.tables(table_id) ON DELETE CASCADE
);

CREATE INDEX idx_rows_row_data_gin ON public.rows USING gin (row_data);

GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE public.rows TO app, mgr;

-- ── row_id allocation ──────────────────────────────────────────────────────

-- The last row_id handed out per table. Only the trigger below touches it.
CREATE TABLE private.table_row_counters (
    table_id bigint CONSTRAINT table_row_counters_table_id_not_null1 NOT NULL,
    last_row_id bigint CONSTRAINT table_row_counters_last_row_id_not_null1 NOT NULL,
    CONSTRAINT table_row_counters_pkey PRIMARY KEY (table_id),
    CONSTRAINT table_row_counters_table_fkey FOREIGN KEY (table_id) REFERENCES public.tables(table_id) ON DELETE CASCADE
);

CREATE FUNCTION public.trg_set_row_id_fn() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'private', 'public', 'pg_temp'
    AS $$
BEGIN
    IF NEW.row_id IS NULL OR NEW.row_id = 0 THEN
        INSERT INTO private.table_row_counters
            (table_id, last_row_id)
        VALUES (NEW.table_id, 1)
        ON CONFLICT (table_id) DO UPDATE
        SET last_row_id = private.table_row_counters.last_row_id + 1
        RETURNING last_row_id INTO NEW.row_id;
    ELSE
        -- An explicitly supplied row_id must still advance the
        -- high-water mark, or the counter stays behind and a later
        -- auto-allocation walks straight into the existing row's key.
        -- RowRepository.create() never supplies one, but V36 seeds rows
        -- directly and mgr tooling can too. GREATEST() so an explicit
        -- id lower than the mark cannot rewind it; a duplicate is still
        -- rejected by the rows primary key, which is the correct owner
        -- of that error.
        INSERT INTO private.table_row_counters
            (table_id, last_row_id)
        VALUES (NEW.table_id, NEW.row_id)
        ON CONFLICT (table_id) DO UPDATE
        SET last_row_id = greatest(
                private.table_row_counters.last_row_id,
                excluded.last_row_id
            );
    END IF;
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_set_row_id_fn() FROM public;
GRANT EXECUTE ON FUNCTION public.trg_set_row_id_fn() TO app, mgr;

CREATE TRIGGER trg_rows_row_id
BEFORE INSERT ON public.rows
FOR EACH ROW EXECUTE FUNCTION public.trg_set_row_id_fn();

-- ── Cell values match the column type ──────────────────────────────────────

-- Whether one JSON value fits a column type. null fits every type; text takes
-- a string, double a number, int a whole number in bigint range, strings an
-- array of strings.
CREATE FUNCTION public._column_value_fits(p_type text, p_value jsonb) RETURNS boolean
    LANGUAGE sql IMMUTABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
    SELECT CASE
        WHEN p_value IS NULL OR jsonb_typeof(p_value) = 'null' THEN TRUE
        WHEN p_type = 'text'   THEN jsonb_typeof(p_value) = 'string'
        WHEN p_type = 'double' THEN jsonb_typeof(p_value) = 'number'
        WHEN p_type = 'int'    THEN
            CASE WHEN jsonb_typeof(p_value) = 'number' THEN
                (p_value #>> '{}')::NUMERIC % 1 = 0
                AND (p_value #>> '{}')::NUMERIC
                    BETWEEN -9223372036854775808 AND 9223372036854775807
            ELSE FALSE END
        WHEN p_type = 'strings' THEN
            CASE WHEN jsonb_typeof(p_value) = 'array' THEN
                NOT EXISTS (
                    SELECT 1 FROM jsonb_array_elements(p_value) AS item
                    WHERE jsonb_typeof(item) <> 'string'
                )
            ELSE FALSE END
        ELSE FALSE
    END;
$$;

REVOKE ALL ON FUNCTION public._column_value_fits(text, jsonb) FROM public;
GRANT EXECUTE ON FUNCTION public._column_value_fits(text, jsonb) TO app, mgr;

-- Check the given cells against the table's columns and return them
-- normalised: an emptied number cell becomes null, an integral 3.0 becomes 3.
CREATE FUNCTION public._check_row_data(p_columns jsonb, p_data jsonb) RETURNS jsonb
    LANGUAGE plpgsql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_column JSONB;
    v_id     TEXT;
    v_type   TEXT;
    v_value  JSONB;
BEGIN
    FOR v_column IN
        SELECT column_data
        FROM jsonb_array_elements(p_columns) AS column_data
        WHERE column_data ->> 'type' IN ('text', 'int', 'double', 'strings')
          AND p_data ? (column_data ->> 'column_id')
    LOOP
        v_id    := v_column ->> 'column_id';
        v_type  := v_column ->> 'type';
        v_value := p_data -> v_id;

        -- An emptied number cell is null, and an integral 3.0 is stored as 3.
        IF v_type IN ('int', 'double')
           AND jsonb_typeof(v_value) = 'string'
           AND btrim(v_value #>> '{}') = '' THEN
            p_data := jsonb_set(p_data, ARRAY[v_id], 'null'::JSONB);
            CONTINUE;
        END IF;

        IF NOT public._column_value_fits(v_type, v_value) THEN
            RAISE EXCEPTION '% column "%" does not take %', v_type, v_column ->> 'name', v_value
                USING ERRCODE = 'invalid_parameter_value';
        END IF;

        IF v_type = 'int' AND jsonb_typeof(v_value) = 'number' THEN
            p_data := jsonb_set(p_data, ARRAY[v_id], to_jsonb((v_value #>> '{}')::NUMERIC::BIGINT));
        END IF;
    END LOOP;

    RETURN p_data;
END;
$$;

REVOKE ALL ON FUNCTION public._check_row_data(jsonb, jsonb) FROM public;
GRANT EXECUTE ON FUNCTION public._check_row_data(jsonb, jsonb) TO app, mgr;

-- On insert, and on update for the cells that changed.
CREATE FUNCTION public.trg_check_row_data_fn() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_columns JSONB;
    v_changed JSONB := NEW.row_data;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        SELECT coalesce(jsonb_object_agg(cell.key, cell.value), '{}'::JSONB)
        INTO   v_changed
        FROM   jsonb_each(NEW.row_data) AS cell
        WHERE  cell.value IS DISTINCT FROM OLD.row_data -> cell.key;

        IF v_changed = '{}'::JSONB THEN
            RETURN NEW;
        END IF;
    END IF;

    SELECT config -> 'columns'
    INTO   v_columns
    FROM   public.tables
    WHERE  table_id = NEW.table_id
    FOR KEY SHARE;

    IF v_columns IS NOT NULL THEN
        NEW.row_data := NEW.row_data || public._check_row_data(v_columns, v_changed);
    END IF;

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_check_row_data_fn() FROM public;

CREATE TRIGGER trg_rows_check_types
BEFORE INSERT OR UPDATE OF row_data ON public.rows
FOR EACH ROW EXECUTE FUNCTION public.trg_check_row_data_fn();
