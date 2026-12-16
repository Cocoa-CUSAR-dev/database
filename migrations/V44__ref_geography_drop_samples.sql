-- =============================================================================
-- V44: remove the sample address rows, moving what points at them first
-- =============================================================================
-- Found in the production E2E test (docs-and-plan#381, XD-1): ref held sample
-- rows next to the real lists:
--   3 provinces (ids aaaaaaaa-...) with the same names as real ones
--     (เชียงใหม่, เชียงราย, ลำพูน),
--   3 districts (bbbbbbbb-...) and the subdistricts under them, some of
--     which do not exist there (ต.คลองวาฬ is in ประจวบคีรีขันธ์).
-- Users in those provinces could only register through the samples, so
-- people, farms, hubs and stations may point at them.
--
-- 1. Each sample row is matched to the real row with the same Thai name (the
--    real rows exist since V43): a province by name, a district by name in
--    that province, a subdistrict by name in that district, or else by a name
--    found only once in the province.
-- 2. Every uuid column named province_id / district_id / subdistrict_id
--    outside ref is moved from the sample row to the real one. Where a row
--    has all three, its district and province are then set from its
--    subdistrict, so the three agree.
-- 3. The sample rows are deleted.
--
-- A sample subdistrict with no single real match (no such name in the
-- province, or more than one) that something points at is not guessed: it
-- is kept, moved under the real district its sample district matches, and
-- listed in a NOTICE for the team to tidy by hand. One with no match that
-- nothing points at is deleted. A sample province or district that
-- something points at with no real match stops the migration (nothing is
-- changed).
--
-- Answers stored as JSON in form.response are not rewritten: they keep the
-- id they were given.
-- =============================================================================

CREATE OR REPLACE FUNCTION pg_temp.geo_name(name text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT btrim(regexp_replace(btrim(coalesce(name, '')),
                                '^(จังหวัด|อำเภอ|เขต|ตำบล|แขวง|จ\.|อ\.|ต\.)\s*', ''))
$$;

-- ---- which rows are samples -------------------------------------------------

CREATE TEMP TABLE sample_province ON COMMIT DROP AS
SELECT province_id AS id, province_name_th AS name_th
FROM ref.province_constant
WHERE province_id::text LIKE 'aaaaaaaa-%';

CREATE TEMP TABLE sample_district ON COMMIT DROP AS
SELECT district_id AS id, district_name_th AS name_th, province_id
FROM ref.district_constant
WHERE district_id::text LIKE 'bbbbbbbb-%'
   OR province_id IN (SELECT id FROM sample_province);

CREATE TEMP TABLE sample_subdistrict ON COMMIT DROP AS
SELECT subdistrict_id AS id, subdistrict_name_th AS name_th, district_id
FROM ref.subdistrict_constant
WHERE subdistrict_id::text LIKE 'cccccccc-%'
   OR district_id IN (SELECT id FROM sample_district);

-- ---- the real row for each sample row ---------------------------------------

CREATE TEMP TABLE moved_province ON COMMIT DROP AS
SELECT DISTINCT ON (sp.id) sp.id AS old_id, p.province_id AS new_id
FROM sample_province sp
JOIN ref.province_constant p
  ON p.province_id NOT IN (SELECT id FROM sample_province)
 AND pg_temp.geo_name(p.province_name_th) = pg_temp.geo_name(sp.name_th)
ORDER BY sp.id, p.province_id;

-- The real province a sample district belongs in: its own, or the real one
-- its sample province moves to.
CREATE TEMP TABLE moved_district ON COMMIT DROP AS
SELECT DISTINCT ON (sd.id) sd.id AS old_id, d.district_id AS new_id
FROM sample_district sd
LEFT JOIN moved_province mp ON mp.old_id = sd.province_id
JOIN ref.district_constant d
  ON d.district_id NOT IN (SELECT id FROM sample_district)
 AND d.province_id = coalesce(mp.new_id, sd.province_id)
 AND pg_temp.geo_name(d.district_name_th) = pg_temp.geo_name(sd.name_th)
ORDER BY sd.id, d.district_id;

-- A sample subdistrict: by name in the real district its district moves to;
-- failing that (some sat under the wrong district), by a name that appears
-- only once in the real province.
CREATE TEMP TABLE sample_subdistrict_place ON COMMIT DROP AS
SELECT ss.id, ss.name_th,
       coalesce(md.new_id, ss.district_id) AS district_id,
       coalesce(mp.new_id, sd_parent.province_id) AS province_id
FROM sample_subdistrict ss
LEFT JOIN moved_district md ON md.old_id = ss.district_id
LEFT JOIN ref.district_constant sd_parent ON sd_parent.district_id = ss.district_id
LEFT JOIN moved_province mp ON mp.old_id = sd_parent.province_id;

CREATE TEMP TABLE moved_subdistrict ON COMMIT DROP AS
SELECT DISTINCT ON (sp.id) sp.id AS old_id, s.subdistrict_id AS new_id
FROM sample_subdistrict_place sp
JOIN ref.subdistrict_constant s
  ON s.subdistrict_id NOT IN (SELECT id FROM sample_subdistrict)
 AND s.district_id = sp.district_id
 AND pg_temp.geo_name(s.subdistrict_name_th) = pg_temp.geo_name(sp.name_th)
ORDER BY sp.id, s.subdistrict_id;

INSERT INTO moved_subdistrict (old_id, new_id)
SELECT sp.id, min(s.subdistrict_id::text)::uuid
FROM sample_subdistrict_place sp
JOIN ref.district_constant d ON d.province_id = sp.province_id
JOIN ref.subdistrict_constant s
  ON s.district_id = d.district_id
 AND s.subdistrict_id NOT IN (SELECT id FROM sample_subdistrict)
 AND d.district_id NOT IN (SELECT id FROM sample_district)
 AND pg_temp.geo_name(s.subdistrict_name_th) = pg_temp.geo_name(sp.name_th)
WHERE sp.id NOT IN (SELECT old_id FROM moved_subdistrict)
GROUP BY sp.id
HAVING count(*) = 1;

-- ---- sample subdistricts kept: no single real match, but in use -------------

CREATE TEMP TABLE referenced_subdistrict (id uuid PRIMARY KEY) ON COMMIT DROP;

DO $$
DECLARE
    col record;
BEGIN
    FOR col IN
        SELECT c.table_schema, c.table_name
        FROM information_schema.columns c
        JOIN information_schema.tables t
          ON t.table_schema = c.table_schema AND t.table_name = c.table_name
        WHERE t.table_type = 'BASE TABLE'
          AND c.table_schema NOT IN ('ref', 'pg_catalog', 'information_schema')
          AND c.table_schema NOT LIKE 'pg_temp%'
          AND c.column_name = 'subdistrict_id'
          AND c.udt_name = 'uuid'
    LOOP
        EXECUTE format(
            'INSERT INTO referenced_subdistrict SELECT DISTINCT x.subdistrict_id FROM %I.%I x'
            ' WHERE x.subdistrict_id IN (SELECT id FROM sample_subdistrict)'
            ' ON CONFLICT DO NOTHING',
            col.table_schema, col.table_name
        );
    END LOOP;
END $$;

CREATE TEMP TABLE kept_subdistrict ON COMMIT DROP AS
SELECT sp.id, sp.name_th, sp.district_id
FROM sample_subdistrict_place sp
WHERE sp.id NOT IN (SELECT old_id FROM moved_subdistrict)
  AND sp.id IN (SELECT id FROM referenced_subdistrict)
  AND sp.district_id NOT IN (SELECT id FROM sample_district);

UPDATE ref.subdistrict_constant s
SET district_id = k.district_id
FROM kept_subdistrict k
WHERE s.subdistrict_id = k.id;

-- Kept rows stay where they are: the reference pass below leaves them alone,
-- but still sets district and province from them.
INSERT INTO moved_subdistrict (old_id, new_id) SELECT id, id FROM kept_subdistrict;

DO $$
DECLARE
    names text;
BEGIN
    SELECT string_agg(k.name_th || ' (' || k.id || ')', ', ' ORDER BY k.name_th) INTO names
    FROM kept_subdistrict k;
    IF names IS NOT NULL THEN
        RAISE NOTICE 'V44: sample subdistricts kept, in use but with no single real match: %', names;
    END IF;
END $$;

-- ---- move every reference, then delete the samples --------------------------

DO $$
DECLARE
    col record;
    moved_table text;
    sample_table text;
    stuck bigint;
    report text := '';
BEGIN
    FOR col IN
        SELECT c.table_schema, c.table_name, c.column_name
        FROM information_schema.columns c
        JOIN information_schema.tables t
          ON t.table_schema = c.table_schema AND t.table_name = c.table_name
        WHERE t.table_type = 'BASE TABLE'
          AND c.table_schema NOT IN ('ref', 'pg_catalog', 'information_schema')
          AND c.table_schema NOT LIKE 'pg_temp%'
          AND c.column_name IN ('province_id', 'district_id', 'subdistrict_id')
          AND c.udt_name = 'uuid'
        ORDER BY 1, 2, 3
    LOOP
        moved_table := 'moved_' || replace(col.column_name, '_id', '');
        sample_table := 'sample_' || replace(col.column_name, '_id', '');
        EXECUTE format(
            'SELECT count(*) FROM %I.%I x WHERE x.%I IN (SELECT id FROM %I)'
            ' AND x.%I NOT IN (SELECT old_id FROM %I)',
            col.table_schema, col.table_name, col.column_name, sample_table,
            col.column_name, moved_table
        ) INTO stuck;
        IF stuck > 0 THEN
            report := report || format(' %s.%s.%s: %s rows;', col.table_schema, col.table_name,
                                       col.column_name, stuck);
        END IF;
        EXECUTE format(
            'UPDATE %I.%I x SET %I = m.new_id FROM %I m WHERE x.%I = m.old_id',
            col.table_schema, col.table_name, col.column_name, moved_table, col.column_name
        );
    END LOOP;
    IF report <> '' THEN
        RAISE EXCEPTION 'V44: rows point at a sample address with no real match:%', report;
    END IF;

    -- Rows with all three: district and province follow the subdistrict, but
    -- only where the subdistrict was a moved sample (nothing else changes).
    FOR col IN
        SELECT c.table_schema, c.table_name
        FROM information_schema.columns c
        JOIN information_schema.tables t
          ON t.table_schema = c.table_schema AND t.table_name = c.table_name
        WHERE t.table_type = 'BASE TABLE'
          AND c.table_schema NOT IN ('ref', 'pg_catalog', 'information_schema')
          AND c.table_schema NOT LIKE 'pg_temp%'
          AND c.column_name IN ('province_id', 'district_id', 'subdistrict_id')
          AND c.udt_name = 'uuid'
        GROUP BY c.table_schema, c.table_name
        HAVING count(*) = 3
    LOOP
        EXECUTE format(
            'UPDATE %I.%I x SET district_id = s.district_id, province_id = d.province_id'
            ' FROM ref.subdistrict_constant s JOIN ref.district_constant d USING (district_id)'
            ' WHERE x.subdistrict_id = s.subdistrict_id'
            '   AND x.subdistrict_id IN (SELECT new_id FROM moved_subdistrict)'
            '   AND (x.district_id IS DISTINCT FROM s.district_id'
            '        OR x.province_id IS DISTINCT FROM d.province_id)',
            col.table_schema, col.table_name
        );
    END LOOP;
END $$;

DELETE FROM ref.subdistrict_constant
WHERE subdistrict_id IN (SELECT id FROM sample_subdistrict)
  AND subdistrict_id NOT IN (SELECT id FROM kept_subdistrict);
DELETE FROM ref.district_constant WHERE district_id IN (SELECT id FROM sample_district);
DELETE FROM ref.province_constant WHERE province_id IN (SELECT id FROM sample_province);
