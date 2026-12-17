-- Photo questions in task forms get their own input type (docs-and-plan#391).
--
-- The "แนบภาพประกอบ" question (field_name 'upload') of the activity, pest
-- and processing task forms was stored as VARCHAR, because no image type
-- existed. The mobile app draws its task forms from input_type, so farmers
-- got an empty text box instead of a photo picker and could not attach a
-- photo. With input_type 'IMAGE':
--   - the app shows a photo picker and uploads the photo first,
--   - backend-hub stores the photo (R2 + storage.file) and the answer keeps
--     the storage.file id,
--   - LINE chat keeps skipping the question (it has no photo flow yet).
--
-- V47: V41-V46 are already taken on dev (V46 is the processing-station geo
-- change, database#60).
--
-- Idempotent: only changes rows that are still VARCHAR.

UPDATE form.question
SET input_type = 'IMAGE'
WHERE field_name = 'upload'
  AND input_type = 'VARCHAR';
