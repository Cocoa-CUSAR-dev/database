-- Which handler-table row each answer wrote (docs-and-plan#381, P-A6-1 and H-A6-1).
--
-- When an answer is submitted, backend-hub saves it in form.response and
-- also inserts the matching columns into the form's handler table (the farm
-- activity table, the harvest table, ...). Nothing recorded which row that
-- was, so editing the answer (PUT /tasks) or correcting it from the review
-- table changed only form.response: the handler table kept the old values,
-- and reports read from it showed them.
--
-- backend-hub now records the row here at submit time and updates that row
-- on an edit or correction, in the same transaction. row_pk holds the
-- handler table's primary key columns and values, e.g. {"activity_id": "..."}.
-- Answers submitted before this have no row here; their handler rows stay as
-- they were (backend-hub cannot tell which row was theirs).
--
-- Numbered V45: V41 and V42 are taken by open branches (feat/system-log,
-- feat/391-image-input-type) and V43-V44 by fix/ref-geography.
--
-- Idempotent, same pattern as V35-V40: only creates what is missing.

CREATE TABLE IF NOT EXISTS form.response_row (
    response_id uuid NOT NULL,
    handler character varying NOT NULL,
    row_pk jsonb NOT NULL,
    created_at timestamp without time zone NOT NULL DEFAULT now(),
    CONSTRAINT pk_response_row PRIMARY KEY (response_id),
    CONSTRAINT fk_response_row_response FOREIGN KEY (response_id)
        REFERENCES form.response (response_id) ON DELETE CASCADE
);
