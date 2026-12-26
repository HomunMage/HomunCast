-- upgrade
-- Row-Level Security. mgr is BYPASSRLS (see V1) so admin paths are
-- unaffected. app sets the session variable app.current_user_id to the
-- signed-in user's id on every request; the policies filter by it.
--
-- Two policy shapes:
--   gdpr.*   : own row only (user_id is the current user)
--   public.* : by workspace membership (read / write / owner)

-- ── Helpers ────────────────────────────────────────────────────────────────

-- SECURITY DEFINER: these read workspace_members and tables without going
-- through the policies that call them, which would otherwise recurse.

-- Whether a user holds an action in a workspace.

CREATE FUNCTION public.check_workspace_permission(
    ws_id uuid,
    u_id uuid,
    p_action character varying
) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    AS $$
    SELECT EXISTS (
        SELECT 1
        FROM   public.workspace_members
        WHERE  workspace_id = ws_id
        AND    user_id      = u_id
        AND    action        = p_action
    );
$$;

REVOKE ALL ON FUNCTION public.check_workspace_permission(uuid, uuid, character varying) FROM public;
GRANT EXECUTE ON FUNCTION public.check_workspace_permission(uuid, uuid, character varying) TO mgr;

-- The workspaces in which the current user holds p_action.
CREATE FUNCTION public.current_user_workspaces(p_action character varying) RETURNS SETOF uuid
    LANGUAGE sql STABLE SECURITY DEFINER ROWS 16 PARALLEL SAFE
    SET search_path TO 'public', 'pg_temp'
    AS $$
    SELECT member.workspace_id
    FROM   public.workspace_members AS member
    WHERE  member.user_id = (
               nullif(current_setting('app.current_user_id', TRUE), '')
           )::UUID
    AND    member.action = p_action;
$$;

REVOKE ALL ON FUNCTION public.current_user_workspaces(character varying) FROM public;
GRANT EXECUTE ON FUNCTION public.current_user_workspaces(character varying) TO app, mgr;

-- The tables of those workspaces.
CREATE FUNCTION public.current_user_tables(p_action character varying) RETURNS SETOF bigint
    LANGUAGE sql STABLE SECURITY DEFINER ROWS 32 PARALLEL SAFE
    SET search_path TO 'public', 'pg_temp'
    AS $$
    SELECT table_data.table_id
    FROM   public.tables AS table_data
    WHERE  table_data.workspace_id IN (
               SELECT public.current_user_workspaces(p_action)
           );
$$;

REVOKE ALL ON FUNCTION public.current_user_tables(character varying) FROM public;
GRANT EXECUTE ON FUNCTION public.current_user_tables(character varying) TO app, mgr;

-- ── gdpr: own row ──────────────────────────────────────────────────────────

-- app_user may also read every user_info row, to show names and emails of other members.
ALTER TABLE gdpr.user_info ENABLE ROW LEVEL SECURITY;

CREATE POLICY user_info_app_read ON gdpr.user_info FOR SELECT TO app_user
USING (TRUE);

CREATE POLICY user_info_self ON gdpr.user_info
USING ((user_id = (nullif(current_setting('app.current_user_id'::text, TRUE), ''::text))::uuid));

ALTER TABLE gdpr.user_password ENABLE ROW LEVEL SECURITY;

CREATE POLICY user_password_self ON gdpr.user_password
USING ((user_id = (nullif(current_setting('app.current_user_id'::text, TRUE), ''::text))::uuid));

-- ── public: by workspace membership ────────────────────────────────────────

ALTER TABLE public.workspaces ENABLE ROW LEVEL SECURITY;

CREATE POLICY workspaces_owner_delete ON public.workspaces FOR DELETE
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('owner'::character varying) AS allowed (workspace_id))));

CREATE POLICY workspaces_owner_insert ON public.workspaces FOR INSERT
WITH CHECK ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('owner'::character varying) AS allowed (workspace_id))));

CREATE POLICY workspaces_owner_update ON public.workspaces FOR UPDATE
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('owner'::character varying) AS allowed (workspace_id))))
WITH CHECK ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('owner'::character varying) AS allowed (workspace_id))));

CREATE POLICY workspaces_read ON public.workspaces FOR SELECT
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('read'::character varying) AS allowed (workspace_id))));

-- An owner manages the member list; everyone sees their own membership rows.
ALTER TABLE public.workspace_members ENABLE ROW LEVEL SECURITY;

CREATE POLICY workspace_members_owner ON public.workspace_members
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('owner'::character varying) AS allowed (workspace_id))));

CREATE POLICY workspace_members_self_read ON public.workspace_members FOR SELECT
USING ((user_id = (nullif(current_setting('app.current_user_id'::text, TRUE), ''::text))::uuid));

ALTER TABLE public.tables ENABLE ROW LEVEL SECURITY;

CREATE POLICY tables_read ON public.tables FOR SELECT
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('read'::character varying) AS allowed (workspace_id))));

CREATE POLICY tables_write_delete ON public.tables FOR DELETE
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))));

CREATE POLICY tables_write_insert ON public.tables FOR INSERT
WITH CHECK ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))));

CREATE POLICY tables_write_update ON public.tables FOR UPDATE
USING ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))))
WITH CHECK ((workspace_id IN ( SELECT allowed.workspace_id
   FROM public.current_user_workspaces('write'::character varying) AS allowed (workspace_id))));

ALTER TABLE public.rows ENABLE ROW LEVEL SECURITY;

CREATE POLICY rows_read ON public.rows FOR SELECT
USING ((table_id IN ( SELECT allowed.table_id
   FROM public.current_user_tables('read'::character varying) AS allowed (table_id))));

CREATE POLICY rows_write_delete ON public.rows FOR DELETE
USING ((table_id IN ( SELECT allowed.table_id
   FROM public.current_user_tables('write'::character varying) AS allowed (table_id))));

CREATE POLICY rows_write_insert ON public.rows FOR INSERT
WITH CHECK ((table_id IN ( SELECT allowed.table_id
   FROM public.current_user_tables('write'::character varying) AS allowed (table_id))));

CREATE POLICY rows_write_update ON public.rows FOR UPDATE
USING ((table_id IN ( SELECT allowed.table_id
   FROM public.current_user_tables('write'::character varying) AS allowed (table_id))))
WITH CHECK ((table_id IN ( SELECT allowed.table_id
   FROM public.current_user_tables('write'::character varying) AS allowed (table_id))));
