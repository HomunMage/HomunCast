-- upgrade
-- Who may do what in a workspace: one row per (workspace, user, action),
-- action being read, write or owner. An owner holds all three rows.

CREATE TABLE public.workspace_members (
    workspace_id uuid NOT NULL,
    user_id uuid NOT NULL,
    action character varying NOT NULL,
    CONSTRAINT workspace_members_action_check CHECK (action IN ('read', 'write', 'owner')),
    CONSTRAINT workspace_members_pkey PRIMARY KEY (workspace_id, user_id, action),
    CONSTRAINT workspace_members_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(user_id) ON DELETE CASCADE,
    CONSTRAINT workspace_members_workspace_id_fkey FOREIGN KEY (workspace_id)
        REFERENCES public.workspaces(workspace_id) ON DELETE CASCADE
);

GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE public.workspace_members TO app, mgr;
