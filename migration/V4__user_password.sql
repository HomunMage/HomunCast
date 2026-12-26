-- upgrade
-- Password login. password_hash is a bcrypt hash; allow_no_pwd marks an
-- account that signs in without one (then no hash may be stored). app has
-- no grant on the table and goes through the two functions below.

CREATE TABLE gdpr.user_password (
    user_id uuid NOT NULL,
    password_hash character varying,
    updated_at timestamp with time zone DEFAULT current_timestamp NOT NULL,
    allow_no_pwd boolean,
    CONSTRAINT user_password_login_mode CHECK (((allow_no_pwd IS NOT TRUE) OR (password_hash IS NULL))),
    CONSTRAINT user_password_pkey PRIMARY KEY (user_id),
    CONSTRAINT user_password_user_id_fkey FOREIGN KEY (user_id) REFERENCES gdpr.user_info(user_id) ON DELETE CASCADE
);

GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE gdpr.user_password TO mgr;

-- ── Own password hash ──────────────────────────────────────────────────────

-- The password hash of the user in app.current_user_id.
CREATE FUNCTION public.get_current_user_password_hash() RETURNS character varying
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'gdpr', 'pg_temp'
    AS $$
DECLARE
    v_user_id UUID;
    v_hash    VARCHAR;
BEGIN
    v_user_id := (nullif(current_setting('app.current_user_id', TRUE), ''))::UUID;
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'authenticated user context required'
            USING ERRCODE = 'insufficient_privilege';
    END IF;

    SELECT password_hash
    INTO   v_hash
    FROM   gdpr.user_password
    WHERE  user_id = v_user_id;

    RETURN v_hash;
END;
$$;

REVOKE ALL ON FUNCTION public.get_current_user_password_hash() FROM public;
GRANT EXECUTE ON FUNCTION public.get_current_user_password_hash() TO app;

-- Store a new hash for the user in app.current_user_id. Ends the no-password mode.
CREATE FUNCTION public.set_current_user_password_hash(
    p_password_hash character varying
) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'gdpr', 'pg_temp'
    AS $$
DECLARE
    v_user_id UUID;
BEGIN
    v_user_id := (nullif(current_setting('app.current_user_id', TRUE), ''))::UUID;
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'authenticated user context required'
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF p_password_hash IS NULL OR p_password_hash = '' THEN
        RAISE EXCEPTION 'password hash is required'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    INSERT INTO gdpr.user_password (user_id, password_hash, allow_no_pwd)
    VALUES (v_user_id, p_password_hash, NULL)
    ON CONFLICT (user_id) DO UPDATE
    SET    password_hash = EXCLUDED.password_hash,
           allow_no_pwd  = NULL,
           updated_at    = now();
END;
$$;

REVOKE ALL ON FUNCTION public.set_current_user_password_hash(character varying) FROM public;
GRANT EXECUTE ON FUNCTION public.set_current_user_password_hash(character varying) TO app;
