-- upgrade
-- Identity table, kept minimal. user_id is the authoritative key; all
-- personal data (email, user_name, profile) lives in gdpr.user_info so a
-- GDPR purge can drop that row and leave the user_id intact elsewhere.
-- role is 'user' or 'admin'.

CREATE TABLE auth.users (
    user_id uuid DEFAULT gen_random_uuid() NOT NULL,
    role character varying DEFAULT 'user'::character varying NOT NULL,
    created_at timestamp with time zone DEFAULT current_timestamp NOT NULL,
    updated_at timestamp with time zone DEFAULT current_timestamp NOT NULL,
    CONSTRAINT users_pkey PRIMARY KEY (user_id)
);

CREATE INDEX ix_users_role ON auth.users USING btree (role);

GRANT SELECT ON TABLE auth.users TO app;
GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE auth.users TO mgr;
