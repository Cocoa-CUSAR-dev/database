-- Wrong sign-in passwords and wrong researcher sign-up codes
-- (docs-and-plan#359, #360).
--
-- backend-hub counts the recent rows of one kind for one subject (and, for
-- sign-up codes, across all subjects) and refuses further tries for a while
-- once a limit is reached. Counting has to live in the database: on Vercel
-- each request may run in a fresh process, so a counter in memory would
-- start from zero every time.
--
-- kind     'login' (a login name) or 'researcher_code' (an account id)
-- subject  an HMAC of the login name or account id, never the text itself:
--          people sometimes type a password into the username box.
--
-- Rows are only needed for a short window; backend-hub deletes rows of a
-- kind older than a day when it writes a new one.
--
-- Needs V38 to be applied first (Flyway runs versions in order).
--
-- Idempotent, same pattern as V35-V38: only creates what is missing.

CREATE TABLE IF NOT EXISTS auth.failed_attempt (
    failed_attempt_id uuid NOT NULL DEFAULT gen_random_uuid(),
    kind character varying(32) NOT NULL,
    subject character varying(64) NOT NULL,
    created_at timestamp without time zone NOT NULL DEFAULT now(),
    CONSTRAINT pk_failed_attempt PRIMARY KEY (failed_attempt_id)
);

-- Hot paths: recent tries for one subject, and recent tries of one kind
-- (the global sign-up code limit and the clean-up).
CREATE INDEX IF NOT EXISTS idx_failed_attempt_kind_subject_created
    ON auth.failed_attempt (kind, subject, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_failed_attempt_kind_created
    ON auth.failed_attempt (kind, created_at);
