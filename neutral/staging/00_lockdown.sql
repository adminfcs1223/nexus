-- Run last in the test database: the same closed posture as the live one. No API role can read a table or run a function
-- in either schema, and every table has row security on. The service reaches the database as its owner only.
revoke all on all functions in schema nexus from public, anon, authenticated, service_role;
revoke all on all tables in schema nexus from public, anon, authenticated, service_role;
revoke all on all functions in schema staging_ops from public, anon, authenticated, service_role;
revoke all on all tables in schema staging_ops from public, anon, authenticated, service_role;
do $$ declare t record; begin for t in select c.oid::regclass r from pg_class c join pg_namespace n on n.oid = relnamespace where nspname in ('nexus', 'staging_ops') and relkind = 'r' and not relrowsecurity loop execute format('alter table %s enable row level security', t.r); end loop; end $$;
