-- upgrade
-- Small key/value cache with an expiry time, in an UNLOGGED table (its
-- content is lost on a crash, which a cache can afford). app and mgr use
-- the three functions; neither has a grant on the table.

CREATE UNLOGGED TABLE private.cache (
    cache_key character varying NOT NULL,
    cache_val jsonb NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    CONSTRAINT cache_pkey PRIMARY KEY (cache_key)
);

CREATE INDEX idx_cache_expires_at ON private.cache USING btree (expires_at);

GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE private.cache TO dba;

-- The value, or NULL when the key is missing or expired.
CREATE FUNCTION private.cache_get(p_key character varying) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'private', 'pg_temp'
    AS $$
DECLARE
    v_val JSONB;
BEGIN
    SELECT cache_val INTO v_val
    FROM   private.cache
    WHERE  cache_key = p_key
    AND    expires_at > now();

    RETURN v_val;
END;
$$;

REVOKE ALL ON FUNCTION private.cache_get(character varying) FROM public;
GRANT EXECUTE ON FUNCTION private.cache_get(character varying) TO app, mgr;

-- Store a value for p_ttl_seconds seconds.
CREATE FUNCTION private.cache_set(
    p_key character varying,
    p_val jsonb,
    p_ttl_seconds integer
) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'private', 'pg_temp'
    AS $$
BEGIN
    INSERT INTO private.cache (cache_key, cache_val, expires_at)
    VALUES (p_key, p_val, now() + make_interval(secs => p_ttl_seconds))
    ON CONFLICT (cache_key) DO UPDATE
        SET cache_val  = EXCLUDED.cache_val,
            expires_at = EXCLUDED.expires_at;
END;
$$;

REVOKE ALL ON FUNCTION private.cache_set(character varying, jsonb, integer) FROM public;
GRANT EXECUTE ON FUNCTION private.cache_set(character varying, jsonb, integer) TO app, mgr;

CREATE FUNCTION private.cache_delete(p_key character varying) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'private', 'pg_temp'
    AS $$
BEGIN
    DELETE FROM private.cache WHERE cache_key = p_key;
END;
$$;

REVOKE ALL ON FUNCTION private.cache_delete(character varying) FROM public;
GRANT EXECUTE ON FUNCTION private.cache_delete(character varying) TO app, mgr;
