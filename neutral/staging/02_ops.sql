-- Test-environment operations. This schema exists ONLY in the Nexus test database; none of it is in the live one, so none of
-- it can be run there. Everything acts on floors marked test = true and nothing else.
create schema if not exists staging_ops;
revoke all on schema staging_ops from public;
create table if not exists staging_ops.environment (name text primary key, created_at timestamptz not null default now());
insert into staging_ops.environment (name) values ('nexus-test') on conflict do nothing;
create table if not exists staging_ops.acceptance_runs (id bigserial primary key, at timestamptz not null default now(), passed int not null, failed int not null, results jsonb not null);
create table if not exists staging_ops.tester_keys (label text primary key, key text not null, created_at timestamptz not null default now());   -- throwaway acceptance keys, held only between prepare and run
alter table staging_ops.environment enable row level security; alter table staging_ops.acceptance_runs enable row level security; alter table staging_ops.tester_keys enable row level security;

create or replace function staging_ops._floor() returns text language sql stable set search_path to 'nexus' as $$ select code from warehouses where test and code = 'HILLSBOROUGH-TEST' $$;

-- A key for a development system, bound to the test floor. Shown once in the answer; only its hash is kept.
create or replace function staging_ops.issue_key(p_company text, p_label text) returns jsonb language plpgsql set search_path to 'nexus' as $$
declare c companies; k text; v_label text := lower(btrim(coalesce(p_label, '')));
begin
  select * into c from companies where code = upper(btrim(coalesce(p_company, '')));
  if c.id is null then return jsonb_build_object('ok', false, 'error', 'bad_request', 'message', 'company is SOULED or SHIPBAY'); end if;
  if v_label !~ '^[a-z0-9-]{3,40}$' then return jsonb_build_object('ok', false, 'error', 'bad_request', 'message', 'label: 3 to 40 lower-case letters, digits or dashes'); end if;
  if exists (select 1 from integrations where source_system = v_label and active) then return jsonb_build_object('ok', false, 'error', 'already_issued', 'message', 'that key is already issued; use staging_ops.rotate_key to replace it'); end if;
  k := integration_create('staging-ops', c.id, v_label, staging_ops._floor(), array['read', 'move']);
  return jsonb_build_object('ok', true, 'environment', 'nexus-test', 'floor', staging_ops._floor(), 'company', c.code, 'label', v_label, 'scopes', array['read', 'move'], 'install_as_secret', 'NEXUS_STAGING_API_KEY', 'key', k,
    'sha256_prefix', left(_hash(k), 8), 'note', 'Shown once. Copy it straight into the development backend''s server-side secret. Never into chat, email, a repository or browser code.');
end $$;
create or replace function staging_ops.revoke_key(p_label text) returns jsonb language plpgsql set search_path to 'nexus' as $$
declare n int;
begin
  -- the label is freed for the replacement; the old row stays, inactive, under a retired name
  update integrations set active = false, source_system = source_system || '-retired-' || left(id::text, 8) where source_system = lower(btrim(p_label)); get diagnostics n = row_count;
  insert into audit_log (actor, action, target, after) values ('staging-ops', 'test_key_revoked', lower(btrim(p_label)), jsonb_build_object('revoked', n));
  return jsonb_build_object('ok', true, 'revoked', n);
end $$;
create or replace function staging_ops.rotate_key(p_company text, p_label text) returns jsonb language plpgsql set search_path to 'nexus' as $$
begin perform staging_ops.revoke_key(p_label); return staging_ops.issue_key(p_company, p_label); end $$;
create or replace function staging_ops.keys() returns jsonb language sql stable set search_path to 'nexus' as $$
  select coalesce(jsonb_agg(jsonb_build_object('label', i.source_system, 'company', c.code, 'floor', i.warehouse, 'scopes', i.scopes, 'active', i.active, 'created_at', i.created_at, 'last_ok_at', i.last_ok_at, 'last_error_at', i.last_error_at, 'sha256_prefix', left(i.key_hash, 8)) order by i.created_at), '[]')
  from integrations i join companies c on c.id = i.company_id $$;

-- Empty the test floor: every fictional pallet, its occupancy, the movement journal and the change feed. Keys and the map stay.
create or replace function staging_ops.reset_floor(p_confirm text) returns jsonb language plpgsql set search_path to 'nexus' as $$
declare f text := staging_ops._floor(); n_occ int; n_moves int; n_pal int; n_chg int; n_cal int;
begin
  if f is null then return jsonb_build_object('ok', false, 'error', 'no_test_floor'); end if;
  if p_confirm is distinct from 'RESET ' || f then return jsonb_build_object('ok', false, 'error', 'not_confirmed', 'message', 'call with ''RESET ' || f || ''''); end if;
  delete from occupancy o using locations l where l.id = o.location_id and l.warehouse = f; get diagnostics n_occ = row_count;
  delete from moves where warehouse = f; get diagnostics n_moves = row_count;
  delete from change_log where warehouse = f; get diagnostics n_chg = row_count;
  delete from calendar_events where warehouse = f; get diagnostics n_cal = row_count;
  delete from pallets where warehouse = f; get diagnostics n_pal = row_count;
  insert into change_log (warehouse, kind) values (f, 'floor_reset');
  insert into audit_log (actor, action, warehouse, after) values ('staging-ops', 'test_floor_reset', f, jsonb_build_object('occupancy', n_occ, 'moves', n_moves, 'pallets', n_pal, 'changes', n_chg, 'calendar', n_cal));
  return jsonb_build_object('ok', true, 'floor', f, 'removed', jsonb_build_object('occupancy', n_occ, 'moves', n_moves, 'pallets', n_pal, 'changes', n_chg, 'calendar', n_cal));
end $$;
-- The movement journal, newest first, including refusals.
create or replace function staging_ops.journal(p_limit int default 100) returns jsonb language sql stable set search_path to 'nexus' as $$
  select coalesce(jsonb_agg(x.j order by x.id desc), '[]') from (select m.id, jsonb_build_object('id', m.id, 'at', m.at, 'company', c.code, 'key', i.source_system, 'kind', m.kind, 'pallet', m.external_id, 'from', f.code, 'to', t.code, 'result', m.result, 'confirmation', m.confirmation) j
    from moves m left join companies c on c.id = m.company_id left join locations f on f.id = m.from_location left join locations t on t.id = m.to_location left join integrations i on m.requester = 'int:' || i.id
    where m.warehouse = staging_ops._floor() order by m.id desc limit least(greatest(coalesce(p_limit, 100), 1), 1000)) x $$;
create or replace function staging_ops.occupancy() returns jsonb language sql stable set search_path to 'nexus' as $$
  select coalesce(jsonb_agg(jsonb_build_object('location', l.code, 'company', c.code, 'pallet', p.external_id, 'zone_status', o.flow, 'since', o.since) order by l.code, o.since), '[]')
  from occupancy o join locations l on l.id = o.location_id join pallets p on p.id = o.pallet_id join companies c on c.id = p.company_id where l.warehouse = staging_ops._floor() $$;
-- Stop and start movements on the test floor (reads keep working while stopped).
create or replace function staging_ops.movements(p_on boolean, p_reason text) returns jsonb language plpgsql set search_path to 'nexus' as $$
declare f text := staging_ops._floor();
begin
  update warehouses set moves_enabled = p_on, last_stopped_at = case when p_on then last_stopped_at else now() end, last_unlocked_at = case when p_on then now() else last_unlocked_at end where code = f and test;
  insert into change_log (warehouse, kind) values (f, case when p_on then 'movements_enabled' else 'movements_stopped' end);
  insert into audit_log (actor, action, warehouse, after) values ('staging-ops', case when p_on then 'test_movements_on' else 'test_movements_off' end, f, jsonb_build_object('reason', coalesce(nullif(btrim(p_reason), ''), '(none given)')));
  return jsonb_build_object('ok', true, 'floor', f, 'moves_enabled', p_on);
end $$;
revoke all on all tables in schema staging_ops from public;
revoke all on all functions in schema staging_ops from public;
