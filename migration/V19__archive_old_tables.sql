-- upgrade
-- Tables LatticeCast archived when table_id changed from a name to a number
-- (its V66). Nothing reads or writes them; they are kept so this schema
-- stays the same as LatticeCast's. Constraint names still carry the names
-- the tables had before they were renamed to *_old.

CREATE TABLE public.tables_old (
    workspace_id uuid CONSTRAINT tables_workspace_id_not_null NOT NULL,
    table_id character varying CONSTRAINT tables_table_id_not_null NOT NULL,
    created_at timestamp with time zone DEFAULT current_timestamp CONSTRAINT tables_created_at_not_null NOT NULL,
    updated_at timestamp with time zone DEFAULT current_timestamp CONSTRAINT tables_updated_at_not_null NOT NULL,
    config jsonb DEFAULT '{"columns": [], "view_order": [], "default_view": null}'::jsonb CONSTRAINT tables_config_not_null NOT NULL,
    created_by uuid,
    updated_by uuid,
    CONSTRAINT tables_table_id_no_dot CHECK ((position(('.'::text) IN (table_id)) = 0)),
    CONSTRAINT tables_old_pkey PRIMARY KEY (workspace_id, table_id),
    CONSTRAINT tables_workspace_id_fkey FOREIGN KEY (workspace_id)
        REFERENCES public.workspaces(workspace_id) ON DELETE CASCADE
);

CREATE TABLE public.rows_old (
    workspace_id uuid CONSTRAINT rows_workspace_id_not_null NOT NULL,
    table_id character varying CONSTRAINT rows_table_id_not_null NOT NULL,
    row_id bigint DEFAULT 0 CONSTRAINT rows_row_id_not_null NOT NULL,
    row_data jsonb DEFAULT '{}'::jsonb CONSTRAINT rows_row_data_not_null NOT NULL,
    created_by uuid,
    updated_by uuid,
    created_at timestamp with time zone DEFAULT current_timestamp CONSTRAINT rows_created_at_not_null NOT NULL,
    updated_at timestamp with time zone DEFAULT current_timestamp CONSTRAINT rows_updated_at_not_null NOT NULL,
    CONSTRAINT rows_old_pkey PRIMARY KEY (workspace_id, table_id, row_id),
    CONSTRAINT rows_workspace_id_table_id_fkey FOREIGN KEY (workspace_id, table_id)
        REFERENCES public.tables_old(workspace_id, table_id) ON UPDATE CASCADE ON DELETE CASCADE
);

CREATE INDEX idx_rd_announcement_8cf0428c421c
ON public.rows_old USING btree (((row_data ->> '8cf0428c-421c-4163-81af-a29dbfeaa30f'::text)))
WHERE ((table_id)::text = 'announcement'::text);

CREATE INDEX idx_rd_announcement_a9f69d8b923b
ON public.rows_old USING btree (((row_data ->> 'a9f69d8b-923b-4e79-8881-88372ef44566'::text)))
WHERE ((table_id)::text = 'announcement'::text);

CREATE INDEX idx_rd_announcement_b6a2d0ae7332
ON public.rows_old USING btree (((row_data ->> 'b6a2d0ae-7332-42c6-96b9-ffd6d721b9b9'::text)))
WHERE ((table_id)::text = 'announcement'::text);

CREATE TABLE public.table_views_old (
    workspace_id uuid CONSTRAINT table_views_workspace_id_not_null NOT NULL,
    table_id character varying CONSTRAINT table_views_table_id_not_null NOT NULL,
    view_id bigint CONSTRAINT table_views_view_id_not_null NOT NULL,
    config jsonb DEFAULT '{}'::jsonb CONSTRAINT table_views_config_not_null NOT NULL,
    created_by uuid,
    updated_by uuid,
    created_at timestamp with time zone DEFAULT current_timestamp CONSTRAINT table_views_created_at_not_null NOT NULL,
    updated_at timestamp with time zone DEFAULT current_timestamp CONSTRAINT table_views_updated_at_not_null NOT NULL,
    CONSTRAINT table_views_valid_type CHECK (
        (config ->> 'type'::text) IN ('table', 'kanban', 'timeline', 'dashboard', 'workflow')
    ),
    CONSTRAINT table_views_old_pkey PRIMARY KEY (workspace_id, table_id, view_id),
    CONSTRAINT table_views_workspace_id_table_id_fkey FOREIGN KEY (workspace_id, table_id)
        REFERENCES public.tables_old(workspace_id, table_id) ON UPDATE CASCADE ON DELETE CASCADE
);

CREATE TABLE private.table_row_counters_old (
    workspace_id uuid CONSTRAINT table_row_counters_workspace_id_not_null NOT NULL,
    table_id character varying CONSTRAINT table_row_counters_table_id_not_null NOT NULL,
    last_row_id bigint CONSTRAINT table_row_counters_last_row_id_not_null NOT NULL,
    CONSTRAINT table_row_counters_old_pkey PRIMARY KEY (workspace_id, table_id),
    CONSTRAINT table_row_counters_workspace_id_table_id_fkey FOREIGN KEY (workspace_id, table_id)
        REFERENCES public.tables_old(workspace_id, table_id) ON UPDATE CASCADE ON DELETE CASCADE
);

CREATE TABLE private.blob_objects_old (
    object_key text CONSTRAINT blob_objects_object_key_not_null NOT NULL,
    workspace_id uuid CONSTRAINT blob_objects_workspace_id_not_null NOT NULL,
    table_id character varying CONSTRAINT blob_objects_table_id_not_null NOT NULL,
    row_id bigint CONSTRAINT blob_objects_row_id_not_null NOT NULL,
    column_id text CONSTRAINT blob_objects_column_id_not_null NOT NULL,
    CONSTRAINT blob_objects_old_pkey PRIMARY KEY (object_key),
    CONSTRAINT blob_objects_workspace_id_table_id_row_id_fkey FOREIGN KEY (workspace_id, table_id, row_id)
        REFERENCES public.rows_old(workspace_id, table_id, row_id) ON UPDATE CASCADE ON DELETE CASCADE
);

-- ── Row-level security ─────────────────────────────────────────────────────

ALTER TABLE public.tables_old ENABLE ROW LEVEL SECURITY;

CREATE POLICY tables_read ON public.tables_old FOR SELECT
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('read'::character varying) AS allowed (workspace_id))));

CREATE POLICY tables_write_delete ON public.tables_old FOR DELETE
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))));

CREATE POLICY tables_write_insert ON public.tables_old FOR INSERT
WITH CHECK ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))));

CREATE POLICY tables_write_update ON public.tables_old FOR UPDATE
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))))
WITH CHECK ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))));

ALTER TABLE public.rows_old ENABLE ROW LEVEL SECURITY;

CREATE POLICY rows_read ON public.rows_old FOR SELECT
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('read'::character varying) AS allowed (workspace_id))));

CREATE POLICY rows_write_delete ON public.rows_old FOR DELETE
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))));

CREATE POLICY rows_write_insert ON public.rows_old FOR INSERT
WITH CHECK ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))));

CREATE POLICY rows_write_update ON public.rows_old FOR UPDATE
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))))
WITH CHECK ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))));

ALTER TABLE public.table_views_old ENABLE ROW LEVEL SECURITY;

CREATE POLICY table_views_read ON public.table_views_old FOR SELECT
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('read'::character varying) AS allowed (workspace_id))));

CREATE POLICY table_views_write_delete ON public.table_views_old FOR DELETE
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))));

CREATE POLICY table_views_write_insert ON public.table_views_old FOR INSERT
WITH CHECK ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))));

CREATE POLICY table_views_write_update ON public.table_views_old FOR UPDATE
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))))
WITH CHECK ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))));

-- ── Seed rows ──────────────────────────────────────────────────────────────

-- The announcement table as it was archived.
SET LOCAL session_replication_role = replica;

INSERT INTO public.tables_old (
    workspace_id, table_id, created_at, updated_at, config, created_by, updated_by
) VALUES (
    '00000000-0000-0000-0000-100000000001',
    'announcement',
    now(),
    now(),
    '{
        "columns": [
            {
                "name": "Title",
                "type": "text",
                "options": {},
                "column_id": "8cf0428c-421c-4163-81af-a29dbfeaa30f"
            },
            {
                "name": "Description",
                "type": "text",
                "options": {},
                "column_id": "b6a2d0ae-7332-42c6-96b9-ffd6d721b9b9"
            },
            {
                "name": "Type",
                "type": "select",
                "options": {
                    "choices": [
                        {
                            "color": "#60a5fa",
                            "value": "server"
                        },
                        {
                            "color": "#4ade80",
                            "value": "app"
                        }
                    ]
                },
                "column_id": "a9f69d8b-923b-4e79-8881-88372ef44566"
            },
            {
                "name": "updated_at",
                "type": "date",
                "options": {},
                "column_id": "d06b0e75-1f6b-4ca2-b93d-5197997e59de"
            },
            {
                "name": "updated_by",
                "type": "text",
                "options": {},
                "column_id": "a842fdb8-bdf1-48b1-b115-1ce67a855c5e"
            },
            {
                "name": "created_at",
                "type": "date",
                "options": {},
                "column_id": "50ac89a9-e444-4569-ba53-dfe9113f10cf"
            },
            {
                "name": "created_by",
                "type": "text",
                "options": {},
                "column_id": "471ae36f-8de5-49f5-beda-4bf9ea807848"
            }
        ],
        "view_order": [
            1
        ],
        "default_view": null
    }',
    NULL,
    '36baf5e2-b9ae-4ef6-9657-3445a323128c'
);

INSERT INTO private.table_row_counters_old (
    workspace_id, table_id, last_row_id
) VALUES (
    '00000000-0000-0000-0000-100000000001',
    'announcement',
    0
);

INSERT INTO public.table_views_old (
    workspace_id, table_id, view_id, config, created_by, updated_by, created_at, updated_at
) VALUES (
    '00000000-0000-0000-0000-100000000001',
    'announcement',
    1,
    '{
        "name": "announcement",
        "type": "table"
    }',
    '36baf5e2-b9ae-4ef6-9657-3445a323128c',
    '36baf5e2-b9ae-4ef6-9657-3445a323128c',
    now(),
    now()
);

SET LOCAL session_replication_role = origin;
