-- storage.geo.source_type: a processing station's location is stored too.
--
-- V8 limited source_type to the four kinds in use then ('plot', 'region',
-- 'hub', 'farm'). Station registration now keeps the map point the app sends
-- (E2E P-A3-2), the same way a hub's is kept, under source_type
-- 'processing_station'; without this the insert fails the CHECK and the whole
-- registration answers 500.

ALTER TABLE storage.geo DROP CONSTRAINT IF EXISTS chk_geo_source_type;

ALTER TABLE storage.geo
    ADD CONSTRAINT chk_geo_source_type
    CHECK (source_type IN ('plot', 'region', 'hub', 'farm', 'processing_station'));
