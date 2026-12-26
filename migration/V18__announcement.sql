-- upgrade
-- The announcement workspace: one built-in workspace with one table, owned
-- by a system user. Every admin gets access through the function below.

-- Give an admin user read, write and owner on the announcement workspace.
CREATE FUNCTION public.grant_announcement_admin(p_user_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_workspace_id UUID;
BEGIN
    PERFORM 1
    FROM auth.users
    WHERE user_id = p_user_id
      AND role = 'admin';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'announcement workspace access requires an admin user';
    END IF;

    SELECT workspace_id
    INTO STRICT v_workspace_id
    FROM public.workspaces
    WHERE workspace_name = 'announcement';

    INSERT INTO public.workspace_members (workspace_id, user_id, action)
    VALUES (v_workspace_id, p_user_id, 'read'),
           (v_workspace_id, p_user_id, 'write'),
           (v_workspace_id, p_user_id, 'owner')
    ON CONFLICT (workspace_id, user_id, action) DO NOTHING;
END;
$$;

REVOKE ALL ON FUNCTION public.grant_announcement_admin(uuid) FROM public;
GRANT EXECUTE ON FUNCTION public.grant_announcement_admin(uuid) TO mgr;

-- ── Seed rows ──────────────────────────────────────────────────────────────

-- The system user, the workspace, its table and the user's membership.
-- Triggers are off so the rows land exactly as LatticeCast has them.
SET LOCAL session_replication_role = replica;

INSERT INTO auth.users (
    user_id, role, created_at, updated_at
) VALUES (
    '36baf5e2-b9ae-4ef6-9657-3445a323128c',
    'user',
    now(),
    now()
);

INSERT INTO gdpr.user_info (
    user_id, email, user_name, config
) VALUES (
    '36baf5e2-b9ae-4ef6-9657-3445a323128c',
    'announcement@latticecast.local',
    'announcement',
    '{}'
);

INSERT INTO public.workspaces (
    workspace_id, workspace_name, created_at, updated_at
) VALUES (
    '00000000-0000-0000-0000-100000000001',
    'announcement',
    now(),
    now()
);

INSERT INTO public.tables (
    table_id, workspace_id, table_name, config, created_by, updated_by, created_at, updated_at
) OVERRIDING SYSTEM VALUE VALUES (
    1,
    '00000000-0000-0000-0000-100000000001',
    'announcement',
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
                "type": "text",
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
                    ],
                    "display": "select"
                },
                "column_id": "a9f69d8b-923b-4e79-8881-88372ef44566"
            },
            {
                "name": "updated_at",
                "type": "int",
                "options": {
                    "display": "date"
                },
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
                "type": "int",
                "options": {
                    "display": "date"
                },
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
    '36baf5e2-b9ae-4ef6-9657-3445a323128c',
    '36baf5e2-b9ae-4ef6-9657-3445a323128c',
    now(),
    now()
);

INSERT INTO public.workspace_members (
    workspace_id, user_id, action
) VALUES (
    '00000000-0000-0000-0000-100000000001',
    '36baf5e2-b9ae-4ef6-9657-3445a323128c',
    'read'
);

SELECT pg_catalog.setval('public.tables_table_id_seq', 1, true);

SET LOCAL session_replication_role = origin;
