-- upgrade
-- Personal data of a user: email, user_name (the login name, 3-32 chars of
-- a-z 0-9 _ -) and a free-form config. Keyed by user_id.

CREATE TABLE gdpr.user_info (
    user_id uuid NOT NULL,
    email character varying NOT NULL,
    user_name character varying(32) NOT NULL,
    config jsonb DEFAULT '{}'::jsonb NOT NULL,
    CONSTRAINT user_info_user_name_check CHECK (((user_name)::text ~ '^[a-z0-9][a-z0-9_-]{2,31}$'::text)),
    CONSTRAINT user_info_email_unique UNIQUE (email),
    CONSTRAINT user_info_pkey PRIMARY KEY (user_id),
    CONSTRAINT user_info_user_name_unique UNIQUE (user_name),
    CONSTRAINT user_info_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(user_id) ON DELETE CASCADE
);

GRANT SELECT, UPDATE ON TABLE gdpr.user_info TO app;
GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE gdpr.user_info TO mgr;
