-- upgrade
-- A table belongs to one workspace. config is JSONB and holds the column
-- list: {"columns": [{"column_id", "name", "type", "options"}, ...]}.
-- table_id is a global identity, table_name is unique within a workspace.

CREATE TABLE public.tables (
    table_id bigint CONSTRAINT tables_table_id_not_null1 NOT NULL,
    workspace_id uuid CONSTRAINT tables_workspace_id_not_null1 NOT NULL,
    table_name text NOT NULL,
    config jsonb DEFAULT '{"columns": [], "view_order": [], "default_view": null}'::jsonb CONSTRAINT tables_config_not_null1 NOT NULL,
    created_by uuid,
    updated_by uuid,
    created_at timestamp with time zone DEFAULT now() CONSTRAINT tables_created_at_not_null1 NOT NULL,
    updated_at timestamp with time zone DEFAULT now() CONSTRAINT tables_updated_at_not_null1 NOT NULL,
    CONSTRAINT tables_table_name_no_dot CHECK ((position(('.'::text) IN (table_name)) = 0)),
    CONSTRAINT tables_table_name_not_blank CHECK ((btrim(table_name) <> ''::text)),
    CONSTRAINT tables_pkey PRIMARY KEY (table_id),
    CONSTRAINT tables_workspace_name_key UNIQUE (workspace_id, table_name),
    CONSTRAINT tables_workspace_fkey FOREIGN KEY (workspace_id)
        REFERENCES public.workspaces(workspace_id) ON DELETE CASCADE
);

ALTER TABLE public.tables ALTER COLUMN table_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.tables_table_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE public.tables TO app, mgr;

GRANT USAGE ON SEQUENCE public.tables_table_id_seq TO app, mgr;

-- ── Column names stay unique ───────────────────────────────────────────────

-- True when no two columns share a name after trimming and lowercasing.
CREATE FUNCTION public._column_names_are_unique(p_columns jsonb) RETURNS boolean
    LANGUAGE sql IMMUTABLE PARALLEL SAFE
    AS $$
    SELECT NOT EXISTS (
        SELECT 1
        FROM jsonb_array_elements(
            CASE
                WHEN jsonb_typeof(p_columns) = 'array' THEN p_columns
                ELSE '[]'::JSONB
            END
        ) AS column_data
        GROUP BY lower(btrim(COALESCE(column_data ->> 'name', '')))
        HAVING count(*) > 1
    );
$$;

REVOKE ALL ON FUNCTION public._column_names_are_unique(jsonb) FROM public;
GRANT EXECUTE ON FUNCTION public._column_names_are_unique(jsonb) TO app, mgr;

CREATE FUNCTION public.trg_validate_column_names() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
    IF NOT public._column_names_are_unique(NEW.config -> 'columns') THEN
        RAISE EXCEPTION 'duplicate normalized column name in table config'
            USING ERRCODE = 'unique_violation';
    END IF;

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_validate_column_names() FROM public;
GRANT EXECUTE ON FUNCTION public.trg_validate_column_names() TO app, mgr;

CREATE TRIGGER trg_tables_validate_column_names
BEFORE INSERT OR UPDATE OF config ON public.tables
FOR EACH ROW EXECUTE FUNCTION public.trg_validate_column_names();
