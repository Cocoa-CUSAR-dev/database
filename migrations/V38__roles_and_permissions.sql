-- docs-and-plan#350: the five roles, every permission key, and which role
-- has which, as a migration.
--
-- Until now these existed only as data in the long-lived databases. A
-- database built from the migrations alone had no roles, so V10-V37 (which
-- grant permissions to roles by name) granted nothing, and backend-hub
-- answered 403 to everyone: a new staging database, a teammate's local
-- database, or CI running the full chain.
--
-- The list is copied from flyway_test after V37 (2026-11-30): 5 roles,
-- 32 keys, 53 grants. Every key backend-hub checks with require()
-- is here.
--
-- Idempotent, same pattern as V35-V37: only creates what is missing. On a
-- database that already has all of this (production, flyway_test) it
-- changes nothing.

INSERT INTO auth.role (role_name)
SELECT v.role_name
FROM (VALUES
    ('farmer'),
    ('hub_collector'),
    ('processor'),
    ('researcher'),
    ('admin')
) AS v(role_name)
WHERE NOT EXISTS (
    SELECT 1 FROM auth.role r WHERE r.role_name = v.role_name
);

INSERT INTO auth.permission (permission_key, description)
SELECT v.key, v.description
FROM (VALUES
    ('create:farm:own', 'Register a farm, or a plot on one of the caller''s farms'),
    ('create:form:all', 'Create a new form (task, sections, and questions)'),
    ('create:hub:own', 'Register the caller''s collection hub'),
    ('create:researcher:own', 'Register own researcher profile'),
    ('create:response:own', 'Submit the caller''s own answer to a task'),
    ('create:station:own', 'Register a processing station run by the caller'),
    ('create:user:any', 'Admin-led user creation'),
    ('delete:researcher:any', 'Delete any researcher profile'),
    ('read:farm:all', 'Read every farm and plot'),
    ('read:farm:own', 'Read the caller''s own farms and their plots'),
    ('read:form:all', 'View all form structures'),
    ('read:form:assigned', 'Read a single form structure for a task assigned to the caller'),
    ('read:hub:all', 'Read every hub and harvest'),
    ('read:hub:own', 'Read the caller''s hub and the harvests received there'),
    ('read:profile:own', 'View own user account details'),
    ('read:report:all', 'View all reports'),
    ('read:researcher:all', 'View all researchers'),
    ('read:researcher:own', 'View own researcher profile'),
    ('read:response:all', 'Read all farmers'' form responses for a task'),
    ('read:response:own', 'Read the caller''s own form responses across tasks'),
    ('read:station:all', 'Read every processing station and batch'),
    ('read:station:own', 'Read the caller''s processing stations and their batches'),
    ('read:task:all', 'Read all data-collection tasks'),
    ('update:farm:own', 'Update the caller''s own farm (e.g. its photo)'),
    ('update:form:all', 'Update form configurations'),
    ('update:password:any', 'Set a temporary password for any account'),
    ('update:profile:own', 'Update own account info/password'),
    ('update:researcher:any', 'Update any researcher profile'),
    ('update:researcher:own', 'Update own researcher profile'),
    ('update:response:all', 'Correct a field on any farmer''s form response'),
    ('update:response:own', 'Edit one of the caller''s own answers to a task'),
    ('update:role:any', 'Grant or remove the researcher and admin roles')
) AS v(key, description)
WHERE NOT EXISTS (
    SELECT 1 FROM auth.permission p WHERE p.permission_key = v.key
);

INSERT INTO auth.role_permission (role_id, permission_id)
SELECT r.role_id, p.permission_id
FROM (VALUES
    ('farmer', 'create:farm:own'),
    ('farmer', 'create:response:own'),
    ('farmer', 'read:farm:own'),
    ('farmer', 'read:form:assigned'),
    ('farmer', 'read:profile:own'),
    ('farmer', 'read:response:own'),
    ('farmer', 'update:farm:own'),
    ('farmer', 'update:profile:own'),
    ('farmer', 'update:response:own'),
    ('hub_collector', 'create:hub:own'),
    ('hub_collector', 'create:response:own'),
    ('hub_collector', 'read:form:assigned'),
    ('hub_collector', 'read:hub:own'),
    ('hub_collector', 'read:profile:own'),
    ('hub_collector', 'read:response:own'),
    ('hub_collector', 'update:profile:own'),
    ('hub_collector', 'update:response:own'),
    ('processor', 'create:response:own'),
    ('processor', 'create:station:own'),
    ('processor', 'read:form:assigned'),
    ('processor', 'read:profile:own'),
    ('processor', 'read:response:own'),
    ('processor', 'read:station:own'),
    ('processor', 'update:profile:own'),
    ('processor', 'update:response:own'),
    ('researcher', 'create:form:all'),
    ('researcher', 'create:researcher:own'),
    ('researcher', 'read:farm:all'),
    ('researcher', 'read:form:all'),
    ('researcher', 'read:hub:all'),
    ('researcher', 'read:profile:own'),
    ('researcher', 'read:report:all'),
    ('researcher', 'read:researcher:own'),
    ('researcher', 'read:response:all'),
    ('researcher', 'read:station:all'),
    ('researcher', 'read:task:all'),
    ('researcher', 'update:form:all'),
    ('researcher', 'update:profile:own'),
    ('researcher', 'update:response:all'),
    ('admin', 'create:user:any'),
    ('admin', 'delete:researcher:any'),
    ('admin', 'read:farm:all'),
    ('admin', 'read:form:all'),
    ('admin', 'read:hub:all'),
    ('admin', 'read:profile:own'),
    ('admin', 'read:report:all'),
    ('admin', 'read:researcher:all'),
    ('admin', 'read:station:all'),
    ('admin', 'update:form:all'),
    ('admin', 'update:password:any'),
    ('admin', 'update:profile:own'),
    ('admin', 'update:researcher:any'),
    ('admin', 'update:role:any')
) AS g(role_name, key)
JOIN auth.role r ON r.role_name = g.role_name
JOIN auth.permission p ON p.permission_key = g.key
WHERE NOT EXISTS (
    SELECT 1 FROM auth.role_permission rp
    WHERE rp.role_id = r.role_id AND rp.permission_id = p.permission_id
);
