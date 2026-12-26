-- upgrade
-- A workspace owns tables. A few reserved names (settings, login, api, ...)
-- are refused.

CREATE TABLE public.workspaces (
    workspace_id uuid DEFAULT gen_random_uuid() NOT NULL,
    workspace_name character varying DEFAULT ''::character varying NOT NULL,
    created_at timestamp with time zone DEFAULT current_timestamp NOT NULL,
    updated_at timestamp with time zone DEFAULT current_timestamp NOT NULL,
    CONSTRAINT workspaces_workspace_name_no_dot CHECK ((position(('.'::text) IN (workspace_name)) = 0)),
    CONSTRAINT workspaces_pkey PRIMARY KEY (workspace_id)
);

ALTER TABLE public.workspaces
    ADD CONSTRAINT workspaces_workspace_name_not_reserved CHECK (
        lower((workspace_name)::text) NOT IN ('settings', 'config', 'members', 'login', 'callback', 'debug', 'api')
    ) NOT VALID;

GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE public.workspaces TO app, mgr;
