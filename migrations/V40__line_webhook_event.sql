-- LINE webhook events backend-hub has already taken (docs-and-plan#371).
--
-- LINE redelivers an event when it did not get an answer in time, with the
-- same webhookEventId. backend-hub handled a redelivered text message again,
-- so a farmer's answer was taken a second time, as the answer to the next
-- question. It now inserts the event id here before handling an event and
-- skips the event when the id is already there. This has to live in the
-- database: on Vercel the two deliveries can reach different instances.
--
-- Rows are only needed while LINE may still redeliver; backend-hub deletes
-- rows older than a day when it writes a new one.
--
-- Idempotent, same pattern as V35-V39: only creates what is missing.

CREATE TABLE IF NOT EXISTS chat.line_webhook_event (
    webhook_event_id character varying(64) NOT NULL,
    received_at timestamp without time zone NOT NULL DEFAULT now(),
    CONSTRAINT pk_line_webhook_event PRIMARY KEY (webhook_event_id)
);

-- The clean-up of old rows.
CREATE INDEX IF NOT EXISTS idx_line_webhook_event_received
    ON chat.line_webhook_event (received_at);
