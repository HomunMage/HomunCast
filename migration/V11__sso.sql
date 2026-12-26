-- upgrade
-- Single sign-on (OAuth 2 authorization-code flow with PKCE). Only mgr
-- reads and writes these tables; tokens and codes are stored as hashes.

-- Applications allowed to sign users in. A confidential client has a secret, a public one does not.
CREATE TABLE private.sso_clients (
    client_id character varying NOT NULL,
    client_kind character varying NOT NULL,
    client_secret_hash character varying,
    display_name character varying NOT NULL,
    is_active boolean DEFAULT TRUE NOT NULL,
    created_at timestamp with time zone DEFAULT current_timestamp NOT NULL,
    updated_at timestamp with time zone DEFAULT current_timestamp NOT NULL,
    CONSTRAINT sso_clients_check CHECK (
        (((client_kind)::text = 'public'::text) AND (client_secret_hash IS NULL))
        OR (((client_kind)::text = 'confidential'::text) AND (client_secret_hash IS NOT NULL))
    ),
    CONSTRAINT sso_clients_client_kind_check CHECK (client_kind IN ('public', 'confidential')),
    CONSTRAINT sso_clients_pkey PRIMARY KEY (client_id)
);

GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE private.sso_clients TO mgr;

-- Where a client may be sent back to. At most one default per client.
CREATE TABLE private.sso_client_redirect_uris (
    client_id character varying NOT NULL,
    redirect_uri text NOT NULL,
    is_default boolean DEFAULT FALSE NOT NULL,
    CONSTRAINT sso_client_redirect_uris_redirect_uri_check CHECK ((position(('#'::text) IN (redirect_uri)) = 0)),
    CONSTRAINT sso_client_redirect_uris_pkey PRIMARY KEY (client_id, redirect_uri),
    CONSTRAINT sso_client_redirect_uris_client_id_fkey FOREIGN KEY (client_id)
        REFERENCES private.sso_clients(client_id) ON DELETE CASCADE
);

CREATE UNIQUE INDEX sso_client_redirect_uris_one_default
ON private.sso_client_redirect_uris USING btree (client_id)
WHERE is_default;

GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE private.sso_client_redirect_uris TO mgr;

-- A signed-in browser session.
CREATE TABLE private.sso_sessions (
    session_id uuid DEFAULT gen_random_uuid() NOT NULL,
    session_token_hash character varying NOT NULL,
    user_id uuid NOT NULL,
    auth_method character varying NOT NULL,
    created_at timestamp with time zone DEFAULT current_timestamp NOT NULL,
    last_seen_at timestamp with time zone DEFAULT current_timestamp NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    revoked_at timestamp with time zone,
    CONSTRAINT sso_sessions_check CHECK ((expires_at > created_at)),
    CONSTRAINT sso_sessions_pkey PRIMARY KEY (session_id),
    CONSTRAINT sso_sessions_session_token_hash_key UNIQUE (session_token_hash),
    CONSTRAINT sso_sessions_user_id_fkey FOREIGN KEY (user_id) REFERENCES gdpr.user_info(user_id) ON DELETE CASCADE
);

CREATE INDEX idx_sso_sessions_active_user
ON private.sso_sessions USING btree (user_id, expires_at)
WHERE (revoked_at IS NULL);

GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE private.sso_sessions TO mgr;

-- One-time codes waiting to be exchanged for tokens.
CREATE TABLE private.sso_authorization_codes (
    code_hash character varying NOT NULL,
    client_id character varying NOT NULL,
    user_id uuid NOT NULL,
    session_id uuid,
    redirect_uri text NOT NULL,
    code_challenge character varying,
    code_challenge_method character varying,
    issued_at timestamp with time zone DEFAULT current_timestamp NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    consumed_at timestamp with time zone,
    flow_type character varying DEFAULT 'authorization_code'::character varying NOT NULL,
    CONSTRAINT sso_authorization_codes_check CHECK ((expires_at > issued_at)),
    CONSTRAINT sso_authorization_codes_check1 CHECK (
        ((code_challenge IS NULL) AND (code_challenge_method IS NULL))
        OR ((code_challenge IS NOT NULL) AND ((code_challenge_method)::text = 'S256'::text))
    ),
    CONSTRAINT sso_authorization_codes_code_challenge_method_check CHECK (
        (code_challenge_method IS NULL)
        OR ((code_challenge_method)::text = 'S256'::text)
    ),
    CONSTRAINT sso_authorization_codes_flow_type_check CHECK (
        flow_type IN ('authorization_code', 'native_launch', 'browser_exchange')
    ),
    CONSTRAINT sso_authorization_codes_pkey PRIMARY KEY (code_hash),
    CONSTRAINT sso_authorization_codes_client_id_fkey FOREIGN KEY (client_id)
        REFERENCES private.sso_clients(client_id) ON DELETE CASCADE,
    CONSTRAINT sso_authorization_codes_session_id_fkey FOREIGN KEY (session_id)
        REFERENCES private.sso_sessions(session_id) ON DELETE SET NULL,
    CONSTRAINT sso_authorization_codes_user_id_fkey FOREIGN KEY (user_id)
        REFERENCES gdpr.user_info(user_id) ON DELETE CASCADE
);

CREATE INDEX idx_sso_authorization_codes_active_expiry
ON private.sso_authorization_codes USING btree (expires_at)
WHERE (consumed_at IS NULL);

CREATE INDEX idx_sso_authorization_codes_active_flow_expiry
ON private.sso_authorization_codes USING btree (flow_type, expires_at)
WHERE (consumed_at IS NULL);

GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE private.sso_authorization_codes TO mgr;

-- Refresh tokens. family_id links a token to the ones it replaced.
CREATE TABLE private.sso_refresh_tokens (
    token_hash character varying NOT NULL,
    family_id uuid NOT NULL,
    client_id character varying,
    user_id uuid NOT NULL,
    session_id uuid,
    issued_at timestamp with time zone DEFAULT current_timestamp NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    revoked_at timestamp with time zone,
    replaced_at timestamp with time zone,
    CONSTRAINT sso_refresh_tokens_check CHECK ((expires_at > issued_at)),
    CONSTRAINT sso_refresh_tokens_pkey PRIMARY KEY (token_hash),
    CONSTRAINT sso_refresh_tokens_client_id_fkey FOREIGN KEY (client_id)
        REFERENCES private.sso_clients(client_id) ON DELETE CASCADE,
    CONSTRAINT sso_refresh_tokens_session_id_fkey FOREIGN KEY (session_id)
        REFERENCES private.sso_sessions(session_id) ON DELETE SET NULL,
    CONSTRAINT sso_refresh_tokens_user_id_fkey FOREIGN KEY (user_id)
        REFERENCES gdpr.user_info(user_id) ON DELETE CASCADE
);

CREATE INDEX idx_sso_refresh_tokens_active_expiry
ON private.sso_refresh_tokens USING btree (expires_at)
WHERE (revoked_at IS NULL);

GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE private.sso_refresh_tokens TO mgr;
