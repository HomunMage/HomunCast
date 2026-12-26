-- upgrade
-- Bootstrap: schemas, roles, login users, default privileges, migration
-- tracking table. Runs as the superuser created by docker-compose
-- (POSTGRES_USER=dba_user).
--
-- V1-V19 together are the state LatticeCast's V1-V90 migrations leave
-- behind (v0.96.1, commit 0ab465e), taken from a pg_dump of a database
-- built from those files and arranged by table and by purpose.
--
-- Roles:
--   dba: DDL (migrations). All schemas.
--   mgr: IT/admin backend. DML on every table, no DDL. BYPASSRLS so admin
--        can see all data.
--   app: end-user session. public CRUD (RLS), gdpr SELECT+UPDATE (own row
--        via RLS), auth SELECT (name resolution).

-- ── Schemas ────────────────────────────────────────────────────────────────

-- auth: identity. gdpr: personal data. private: internal tables the app
-- reaches only through functions. public: workspaces, tables and rows.
CREATE SCHEMA auth;
CREATE SCHEMA gdpr;
-- migrate.py creates this one before the first file runs.
CREATE SCHEMA IF NOT EXISTS private;

-- ── Group roles (NOLOGIN) ──────────────────────────────────────────────────

DO $$ BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'dba') THEN
        CREATE ROLE dba;
    END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'mgr') THEN
        CREATE ROLE mgr BYPASSRLS;
    END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'app') THEN
        CREATE ROLE app;
    END IF;
END $$;

-- ── Login users (inherit group roles) ──────────────────────────────────────

DO $$ BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'mgr_user') THEN
        CREATE USER mgr_user IN ROLE mgr;
    END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'app_user') THEN
        CREATE USER app_user IN ROLE app;
    END IF;
END $$;

GRANT dba TO dba_user;

-- The login session reads auth rows before any user is authenticated.
ALTER ROLE mgr_user BYPASSRLS;

-- ── Schema access ──────────────────────────────────────────────────────────

GRANT ALL ON SCHEMA public TO dba;
GRANT USAGE ON SCHEMA public TO mgr;
GRANT USAGE ON SCHEMA public TO app;
GRANT ALL ON SCHEMA auth TO dba;
GRANT USAGE ON SCHEMA auth TO mgr;
GRANT USAGE ON SCHEMA auth TO app;
GRANT ALL ON SCHEMA gdpr TO dba;
GRANT USAGE ON SCHEMA gdpr TO mgr;
GRANT USAGE ON SCHEMA gdpr TO app;
GRANT ALL ON SCHEMA private TO dba;
GRANT USAGE ON SCHEMA private TO mgr;
GRANT USAGE ON SCHEMA private TO app;

-- ── Default privileges ─────────────────────────────────────────────────────

-- What mgr and app receive on tables and sequences that role dba creates later.
ALTER DEFAULT PRIVILEGES FOR ROLE dba IN SCHEMA auth GRANT USAGE ON SEQUENCES TO mgr;
ALTER DEFAULT PRIVILEGES FOR ROLE dba IN SCHEMA auth GRANT SELECT,INSERT,DELETE,UPDATE ON TABLES TO mgr;
ALTER DEFAULT PRIVILEGES FOR ROLE dba IN SCHEMA auth GRANT SELECT ON TABLES TO app;
ALTER DEFAULT PRIVILEGES FOR ROLE dba IN SCHEMA gdpr GRANT USAGE ON SEQUENCES TO mgr;
ALTER DEFAULT PRIVILEGES FOR ROLE dba IN SCHEMA gdpr GRANT SELECT,INSERT,DELETE,UPDATE ON TABLES TO mgr;
ALTER DEFAULT PRIVILEGES FOR ROLE dba IN SCHEMA gdpr GRANT SELECT,UPDATE ON TABLES TO app;
ALTER DEFAULT PRIVILEGES FOR ROLE dba IN SCHEMA private GRANT USAGE ON SEQUENCES TO mgr;
ALTER DEFAULT PRIVILEGES FOR ROLE dba IN SCHEMA private GRANT SELECT,INSERT,DELETE,UPDATE ON TABLES TO mgr;
ALTER DEFAULT PRIVILEGES FOR ROLE dba IN SCHEMA public GRANT USAGE ON SEQUENCES TO mgr;
ALTER DEFAULT PRIVILEGES FOR ROLE dba IN SCHEMA public GRANT USAGE ON SEQUENCES TO app;
ALTER DEFAULT PRIVILEGES FOR ROLE dba IN SCHEMA public GRANT SELECT,INSERT,DELETE,UPDATE ON TABLES TO mgr;
ALTER DEFAULT PRIVILEGES FOR ROLE dba IN SCHEMA public GRANT SELECT,INSERT,DELETE,UPDATE ON TABLES TO app;

-- ── search_path per role ───────────────────────────────────────────────────

ALTER ROLE dba SET search_path TO public, auth, gdpr, private;
ALTER ROLE mgr SET search_path TO public, auth, gdpr;
ALTER ROLE app SET search_path TO public, auth, gdpr;

-- ── Time zone ──────────────────────────────────────────────────────────────

-- Applies to new connections.
DO $$
BEGIN
    EXECUTE format(
        'ALTER DATABASE %I SET timezone = ''UTC''',
        current_database()
    );
END;
$$;

-- ── Migration tracking ─────────────────────────────────────────────────────

-- migrate.py creates this table before the first file, with applied_at as a
-- plain TIMESTAMP.
CREATE TABLE IF NOT EXISTS private.schema_migrations (
    filename character varying PRIMARY KEY,
    checksum character varying DEFAULT ''::character varying NOT NULL,
    applied_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);

ALTER TABLE private.schema_migrations
ALTER COLUMN applied_at TYPE timestamp with time zone USING applied_at AT TIME ZONE 'UTC',
ALTER COLUMN applied_at SET DEFAULT CURRENT_TIMESTAMP;

GRANT SELECT,INSERT,UPDATE ON TABLE private.schema_migrations TO dba;
