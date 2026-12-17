-- System log (Sprint 10): the `system` schema for settings, the app log and
-- the event log that records how people use the apps.
-- Design: cocoa-docs docs/plans/tracking-plan.md and
-- docs/plans/system-log-implementation.md.
--
-- system.config      one row per setting; every tracking tick starts off,
--                    so applying this changes nothing in the apps.
-- system.app_log     short rows for warnings and errors (Sentry keeps the
--                    stack traces; sentry_event_id links the two).
-- system.event_log   what people did: flows, steps, fields, business events.
--
-- Views:
-- system.user_test_group  each user's test group, from the team's test-code
--                         form (the latest answer wins). No answer = no row.
-- system.live_now         one row per user active in the last 30 minutes.
-- system.flow_run         one row per flow attempt.
-- system.flow_step        one row per step entered within an attempt.
--
-- Needs V39 first (Flyway runs versions in order).
-- Idempotent, same pattern as V35-V39: only creates what is missing.

CREATE SCHEMA IF NOT EXISTS system;

-- ---------------------------------------------------------------- config

CREATE TABLE IF NOT EXISTS system.config (
    key character varying(64) NOT NULL,
    value jsonb NOT NULL,
    description character varying,
    updated_at timestamp with time zone NOT NULL DEFAULT now(),
    updated_by uuid,
    CONSTRAINT pk_system_config PRIMARY KEY (key),
    CONSTRAINT fk_system_config_updated_by FOREIGN KEY (updated_by)
        REFERENCES auth.user_account (user_id) ON DELETE SET NULL
);

-- The apps reload their settings when this number changes (it comes back
-- on every POST /events), so there is no separate polling for settings.
CREATE SEQUENCE IF NOT EXISTS system.config_version_seq;

CREATE OR REPLACE FUNCTION system.touch_config() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    NEW.updated_at := now();
    PERFORM nextval('system.config_version_seq');
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_system_config_touch ON system.config;
CREATE TRIGGER trg_system_config_touch
    BEFORE INSERT OR UPDATE ON system.config
    FOR EACH ROW EXECUTE FUNCTION system.touch_config();

INSERT INTO system.config (key, value, description)
SELECT v.key, v.value::jsonb, v.description
FROM (VALUES
    ('log.level', '"info"',
     'Lowest severity written to app_log and event_log: error, warn, info or debug'),
    ('log.retention_days', '{"app_log": 90, "event_log": 180, "debug": 14}',
     'How long rows are kept before the nightly clean-up deletes them'),
    ('tracking.audience', '"all"',
     'Who is tracked when a flow is on: "all" signed-in users, or a list of test groups'),
    ('tracking.flows',
     '{"line_join":      {"on": false, "detail": false, "until": null},
       "register":       {"on": false, "detail": false, "until": null},
       "login":          {"on": false, "detail": false, "until": null},
       "fill_form":      {"on": false, "detail": false, "until": null, "forms": null},
       "create_form":    {"on": false, "detail": false, "until": null},
       "review_correct": {"on": false, "detail": false, "until": null},
       "export_report":  {"on": false, "detail": false, "until": null}}',
     'Per flow: on, field-level detail, auto-off time, and (fill_form) which forms; null forms = all'),
    ('tracking.business_events', 'true',
     'Business events (login_failed, role_added, ...) written by the backend'),
    ('live.stuck_after_sec', '90',
     'Same step this long (with heartbeats still arriving) shows as Stuck'),
    ('live.lost_after_sec', '90',
     'Nothing heard for this long shows as Lost contact'),
    ('tracking.abandon_after_min', '30',
     'An attempt with no event for this long is closed as abandoned (reason: timeout)'),
    ('test.form', '{"form_id": null, "field": "test_code"}',
     'The form people use to enter their test code, and the answer field holding it'),
    ('posthog.replay_enabled', 'false',
     'Turn on PostHog session replay in the mobile and web apps'),
    ('signup.researcher_code', '""',
     'The code a new researcher signs up with; empty = nobody can sign up as one')
) AS v(key, value, description)
WHERE NOT EXISTS (SELECT 1 FROM system.config c WHERE c.key = v.key);

-- ---------------------------------------------------------------- app_log

CREATE TABLE IF NOT EXISTS system.app_log (
    app_log_id bigint GENERATED ALWAYS AS IDENTITY,
    ts timestamp with time zone NOT NULL DEFAULT now(),
    severity character varying(8) NOT NULL,
    source character varying(16) NOT NULL,
    module character varying(128),
    message text NOT NULL,
    request_id character varying(64),
    user_id uuid,
    sentry_event_id character varying(64),
    props jsonb NOT NULL DEFAULT '{}'::jsonb,
    CONSTRAINT pk_system_app_log PRIMARY KEY (app_log_id),
    CONSTRAINT ck_system_app_log_severity CHECK (severity IN ('error', 'warn', 'info', 'debug')),
    CONSTRAINT ck_system_app_log_source CHECK (source IN ('backend', 'mobile', 'web', 'line', 'cron'))
);

CREATE INDEX IF NOT EXISTS idx_system_app_log_ts ON system.app_log (ts DESC);
CREATE INDEX IF NOT EXISTS idx_system_app_log_severity_ts ON system.app_log (severity, ts DESC);
CREATE INDEX IF NOT EXISTS idx_system_app_log_request_id ON system.app_log (request_id);

-- ---------------------------------------------------------------- event_log

-- No foreign key on user_id: logging must never fail because of it, and a
-- deleted account must not take its history with it.
CREATE TABLE IF NOT EXISTS system.event_log (
    event_id bigint GENERATED ALWAYS AS IDENTITY,
    event_uuid uuid NOT NULL,
    ts timestamp with time zone NOT NULL DEFAULT now(),
    client_ts timestamp with time zone,
    -- When it happened: the device's time, but never later than arrival (a
    -- phone clock that runs ahead). Events of one batch all arrive with the
    -- same ts, and a phone back online sends events from long ago, so every
    -- view orders and measures by this, not by ts. ts stays "last heard".
    at timestamp with time zone GENERATED ALWAYS AS (LEAST(COALESCE(client_ts, ts), ts)) STORED,
    severity character varying(8) NOT NULL DEFAULT 'info',
    category character varying(16) NOT NULL,
    event character varying(64) NOT NULL,
    channel character varying(8) NOT NULL,
    user_id uuid,
    role character varying(32),
    flow character varying(32),
    flow_id uuid,
    step character varying(128),
    seq integer,
    form_id uuid,
    request_id character varying(64),
    session_id character varying(128),
    app_version character varying(32),
    props jsonb NOT NULL DEFAULT '{}'::jsonb,
    CONSTRAINT pk_system_event_log PRIMARY KEY (event_id),
    -- Retries from the apps send the same uuid again; ON CONFLICT drops them.
    CONSTRAINT uq_system_event_log_event_uuid UNIQUE (event_uuid),
    CONSTRAINT ck_system_event_log_severity CHECK (severity IN ('error', 'warn', 'info', 'debug')),
    CONSTRAINT ck_system_event_log_category CHECK (category IN ('auth', 'account', 'flow', 'farm', 'research', 'system')),
    CONSTRAINT ck_system_event_log_channel CHECK (channel IN ('mobile', 'web', 'line', 'backend')),
    CONSTRAINT ck_system_event_log_flow CHECK (flow IS NULL OR flow IN
        ('line_join', 'register', 'login', 'fill_form', 'create_form', 'review_correct',
         'export_report')),
    CONSTRAINT ck_system_event_log_flow_id CHECK ((flow IS NULL) = (flow_id IS NULL))
);

-- Live page: last 30 minutes. Analysis: one attempt's events in order.
-- Per person: their history.
CREATE INDEX IF NOT EXISTS idx_system_event_log_ts ON system.event_log (ts DESC);
CREATE INDEX IF NOT EXISTS idx_system_event_log_flow_id ON system.event_log (flow_id, seq)
    WHERE flow_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_system_event_log_user_ts ON system.event_log (user_id, ts DESC);
CREATE INDEX IF NOT EXISTS idx_system_event_log_event_ts ON system.event_log (event, ts DESC);

-- ---------------------------------------------------------------- views

-- Test group: a label, not a gate. Only people who answered the test-code
-- form have a row; the dashboard shows everyone else as "No group yet".
CREATE OR REPLACE VIEW system.user_test_group AS
SELECT DISTINCT ON (r.user_id)
    r.user_id,
    upper(trim(r.answer ->> (cfg.value ->> 'field'))) AS test_group,
    r.submitted_at AS set_at
FROM form.response r
JOIN system.config cfg ON cfg.key = 'test.form'
WHERE cfg.value ->> 'form_id' IS NOT NULL
  AND r.task_form_id = (cfg.value ->> 'form_id')::uuid
  AND nullif(trim(r.answer ->> (cfg.value ->> 'field')), '') IS NOT NULL
ORDER BY r.user_id, r.submitted_at DESC;

-- One row per attempt. Active time leaves out time spent outside the app
-- (app_paused -> app_resumed). Outcome: completed, abandoned, or open.
CREATE OR REPLACE VIEW system.flow_run AS
WITH ev AS (
    SELECT e.*,
           lead(e.at) OVER (PARTITION BY e.flow_id ORDER BY e.at, e.seq) AS next_at
    FROM system.event_log e
    WHERE e.flow_id IS NOT NULL
)
SELECT
    flow_id,
    min(flow) AS flow,
    (array_agg(user_id ORDER BY at, seq) FILTER (WHERE user_id IS NOT NULL))[1] AS user_id,
    (array_agg(channel ORDER BY at, seq))[1] AS channel,
    (array_agg(form_id ORDER BY at, seq) FILTER (WHERE form_id IS NOT NULL))[1] AS form_id,
    min(at) AS started_at,
    max(at) AS last_event_at,
    CASE
        WHEN bool_or(event = 'flow_completed') THEN 'completed'
        WHEN bool_or(event = 'flow_abandoned') THEN 'abandoned'
        ELSE 'open'
    END AS outcome,
    (array_agg(step ORDER BY at DESC, seq DESC) FILTER (WHERE step IS NOT NULL))[1] AS last_step,
    max(at) - min(at) AS total_time,
    (max(at) - min(at))
      - coalesce(sum(next_at - at) FILTER (WHERE event = 'app_paused'), interval '0') AS active_time,
    count(*) FILTER (WHERE event = 'validation_failed') AS invalid_count,
    count(*) FILTER (WHERE event = 'back_pressed') AS back_count,
    count(*) FILTER (WHERE event = 'error_shown') AS error_count,
    count(*) FILTER (WHERE event = 'app_paused') AS paused_count
FROM ev
GROUP BY flow_id;

-- One row per step entered, with how long until the next step began (or,
-- for the last step, until the attempt was completed or abandoned; still
-- open = no end yet).
CREATE OR REPLACE VIEW system.flow_step AS
WITH ended AS (
    SELECT flow_id, min(at) AS ended_at
    FROM system.event_log
    WHERE event IN ('flow_completed', 'flow_abandoned') AND flow_id IS NOT NULL
    GROUP BY flow_id
),
entered AS (
    SELECT e.flow_id, e.flow, e.user_id, e.step, e.at AS entered_at,
           coalesce(lead(e.at) OVER (PARTITION BY e.flow_id ORDER BY e.at, e.seq), d.ended_at) AS left_at,
           row_number() OVER (PARTITION BY e.flow_id ORDER BY e.at, e.seq) AS step_no
    FROM system.event_log e
    LEFT JOIN ended d ON d.flow_id = e.flow_id
    WHERE e.event = 'step_entered' AND e.flow_id IS NOT NULL
)
SELECT
    s.flow_id, s.flow, s.user_id, s.step_no, s.step, s.entered_at, s.left_at,
    s.left_at - s.entered_at AS time_on_step,
    (SELECT count(*) FROM system.event_log x
      WHERE x.flow_id = s.flow_id AND x.step = s.step AND x.event = 'validation_failed'
        AND x.at >= s.entered_at AND (s.left_at IS NULL OR x.at < s.left_at)) AS invalid_count
FROM entered s;

-- One row per person heard from in the last 30 minutes: their last event
-- and the step they are on. The backend works out Stuck / Away / Lost
-- contact from these columns and the live.* settings.
CREATE OR REPLACE VIEW system.live_now AS
WITH recent AS (
    SELECT * FROM system.event_log
    WHERE ts > now() - interval '30 minutes' AND user_id IS NOT NULL
),
-- "Last heard" is when something last arrived (ts); "last event" is the
-- latest thing that happened (at, then seq within one attempt).
heard AS (
    SELECT user_id, max(ts) AS last_seen_at FROM recent GROUP BY user_id
),
last_event AS (
    SELECT DISTINCT ON (user_id) user_id, event AS last_event, channel, flow, flow_id
    FROM recent
    ORDER BY user_id, at DESC, seq DESC NULLS LAST
),
-- The step of the attempt they are on now, not of an older one.
last_step AS (
    SELECT DISTINCT ON (flow_id) flow_id, step, at AS step_entered_at
    FROM recent
    WHERE event = 'step_entered'
    ORDER BY flow_id, at DESC, seq DESC NULLS LAST
)
SELECT
    l.user_id, h.last_seen_at, l.last_event, l.channel, l.flow, l.flow_id,
    s.step, s.step_entered_at,
    (SELECT count(*) FROM recent r
      WHERE r.user_id = l.user_id AND r.flow_id = l.flow_id AND r.step = s.step
        AND r.event IN ('validation_failed', 'back_pressed')
        AND r.at >= s.step_entered_at) AS trouble_on_step,
    g.test_group
FROM last_event l
JOIN heard h ON h.user_id = l.user_id
LEFT JOIN last_step s ON s.flow_id = l.flow_id
LEFT JOIN system.user_test_group g ON g.user_id = l.user_id;

-- ---------------------------------------------------------------- permissions

INSERT INTO auth.permission (permission_key, description)
SELECT v.key, v.description
FROM (VALUES
    ('read:event_log:all', 'See the live and analysis pages of the event log'),
    ('read:app_log:all', 'See the app log (warnings and errors)'),
    ('update:system_config:all', 'Change system settings, such as which flows are tracked')
) AS v(key, description)
WHERE NOT EXISTS (
    SELECT 1 FROM auth.permission p WHERE p.permission_key = v.key
);

INSERT INTO auth.role_permission (role_id, permission_id)
SELECT r.role_id, p.permission_id
FROM (VALUES
    ('researcher', 'read:event_log:all'),
    ('admin', 'read:event_log:all'),
    ('admin', 'read:app_log:all'),
    ('admin', 'update:system_config:all')
) AS g(role_name, key)
JOIN auth.role r ON r.role_name = g.role_name
JOIN auth.permission p ON p.permission_key = g.key
WHERE NOT EXISTS (
    SELECT 1 FROM auth.role_permission rp
    WHERE rp.role_id = r.role_id AND rp.permission_id = p.permission_id
);
