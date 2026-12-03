-- The demo world and the real one never meet. A platform administrator from
-- the demo world (its companies carry is_demo) must not read real objects,
-- budgets, tranches or acts through the platform_admin_* policies. Only an
-- administrator outside the demo world holds these rights in the database.

CREATE OR REPLACE FUNCTION app_is_platform_admin() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(
    (SELECT platform_admin AND NOT is_demo FROM users WHERE id = app_uid()),
    false
  )
$$;

REVOKE ALL ON FUNCTION app_is_platform_admin() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app_is_platform_admin() TO ibuild_app;
