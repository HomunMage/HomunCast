-- upgrade
-- Workspace operations called by the backend.

-- Create a workspace and make the current user its owner (read, write and owner rows).
CREATE FUNCTION public.create_workspace(p_workspace_name character varying) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_workspace_id UUID;
    v_user_id      UUID;
    v_now          TIMESTAMPTZ;
BEGIN
    v_user_id := (nullif(current_setting('app.current_user_id', TRUE), ''))::UUID;
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'authenticated user context required'
            USING ERRCODE = 'insufficient_privilege';
    END IF;

    INSERT INTO public.workspaces (workspace_name)
    VALUES (p_workspace_name)
    RETURNING workspace_id, created_at INTO v_workspace_id, v_now;

    INSERT INTO public.workspace_members (workspace_id, user_id, action)
    VALUES (v_workspace_id, v_user_id, 'read'),
           (v_workspace_id, v_user_id, 'write'),
           (v_workspace_id, v_user_id, 'owner');

    RETURN jsonb_build_object(
        'workspace_id',   v_workspace_id,
        'workspace_name', p_workspace_name,
        'created_at',     v_now,
        'updated_at',     v_now
    );
END;
$$;

REVOKE ALL ON FUNCTION public.create_workspace(character varying) FROM public;
GRANT EXECUTE ON FUNCTION public.create_workspace(character varying) TO app;

-- Set a member's level. The levels nest (read < write < owner): rows up to
-- p_level are added and the ones above it removed. Runs with the caller's
-- rights, so the workspace_members policies decide who may call it.
CREATE FUNCTION public.grant_workspace_action(
    p_workspace_id uuid,
    p_user_id uuid,
    p_level character varying
) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF p_level NOT IN ('read', 'write', 'owner') THEN
        RAISE EXCEPTION 'Invalid level: %', p_level;
    END IF;

    INSERT INTO public.workspace_members (workspace_id, user_id, action)
    VALUES (p_workspace_id, p_user_id, 'read')
    ON CONFLICT (workspace_id, user_id, action) DO NOTHING;

    IF p_level IN ('write', 'owner') THEN
        INSERT INTO public.workspace_members (workspace_id, user_id, action)
        VALUES (p_workspace_id, p_user_id, 'write')
        ON CONFLICT (workspace_id, user_id, action) DO NOTHING;
    ELSE
        DELETE FROM public.workspace_members
        WHERE  workspace_id = p_workspace_id
        AND    user_id      = p_user_id
        AND    action        = 'write';
    END IF;

    IF p_level = 'owner' THEN
        INSERT INTO public.workspace_members (workspace_id, user_id, action)
        VALUES (p_workspace_id, p_user_id, 'owner')
        ON CONFLICT (workspace_id, user_id, action) DO NOTHING;
    ELSE
        DELETE FROM public.workspace_members
        WHERE  workspace_id = p_workspace_id
        AND    user_id      = p_user_id
        AND    action        = 'owner';
    END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.grant_workspace_action(uuid, uuid, character varying) FROM public;
GRANT EXECUTE ON FUNCTION public.grant_workspace_action(uuid, uuid, character varying) TO app, mgr;

-- Every workspace and table the current user is a member of, in one JSON document.
CREATE FUNCTION public.get_workspaces_tables() RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
    v_user_id UUID;
BEGIN
    v_user_id := (nullif(current_setting('app.current_user_id', TRUE), ''))::UUID;
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'authenticated user context required'
            USING ERRCODE = 'insufficient_privilege';
    END IF;

    RETURN jsonb_build_object(
        'workspaces', coalesce((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'workspace_id',   workspace.workspace_id,
                    'workspace_name', workspace.workspace_name,
                    'created_at',     workspace.created_at
                )
                ORDER BY workspace.workspace_name, workspace.created_at, workspace.workspace_id
            )
            FROM public.workspaces AS workspace
            WHERE EXISTS (
                SELECT 1
                FROM public.workspace_members AS member
                WHERE member.workspace_id = workspace.workspace_id
                  AND member.user_id = v_user_id
            )
        ), '[]'::JSONB),
        'tables', coalesce((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'workspace_id', table_data.workspace_id,
                    'table_id',     table_data.table_id,
                    'table_name',   table_data.table_name,
                    'config',       table_data.config
                )
                ORDER BY table_data.workspace_id, table_data.table_name
            )
            FROM public.tables AS table_data
            WHERE EXISTS (
                SELECT 1
                FROM public.workspace_members AS member
                WHERE member.workspace_id = table_data.workspace_id
                  AND member.user_id = v_user_id
            )
        ), '[]'::JSONB)
    );
END;
$$;

REVOKE ALL ON FUNCTION public.get_workspaces_tables() FROM public;
GRANT EXECUTE ON FUNCTION public.get_workspaces_tables() TO app, mgr;
