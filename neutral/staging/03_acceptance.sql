-- Acceptance run for the test environment: real requests to this environment's own service address, with two throwaway keys
-- (one per company), fictional pallets, and a floor left empty at the end. Two calls, because the keys must exist before the
-- service can see them:   select staging_ops.acceptance_prepare();   then   select staging_ops.acceptance_run('<base url>');   then   select staging_ops.acceptance_closed('<base url>');
-- The run deactivates the throwaway keys and removes their stored copies. Results are kept in staging_ops.acceptance_runs.
create or replace function staging_ops.acceptance_prepare() returns jsonb language plpgsql set search_path to 'nexus' as $$
declare f text := staging_ops._floor(); c record;
begin
  perform staging_ops.revoke_key('acceptance-shipbay'); perform staging_ops.revoke_key('acceptance-souled'); delete from staging_ops.tester_keys;
  for c in select id, code from companies where code in ('SHIPBAY', 'SOULED') loop
    insert into staging_ops.tester_keys (label, key) values ('acceptance-' || lower(c.code), integration_create('staging-ops', c.id, 'acceptance-' || lower(c.code), f, array['read', 'move']));
  end loop;
  return jsonb_build_object('ok', true, 'floor', f, 'testers', 2);
end $$;
-- One request to the service. Replaced by a direct-call stand-in only in the local test of this script.
create or replace function staging_ops._call(p_base text, p_method text, p_path text, p_key text, p_body jsonb, p_idem text) returns jsonb language plpgsql as $$
declare h extensions.http_header[] := '{}'; r extensions.http_response; b jsonb;
begin
  if p_key is not null then h := h || extensions.http_header('Authorization', 'Bearer ' || p_key); end if;
  if p_idem is not null then h := h || extensions.http_header('Idempotency-Key', p_idem); end if;
  r := extensions.http(row(p_method, p_base || p_path, h, case when p_body is null then null else 'application/json' end, p_body::text)::extensions.http_request);
  begin b := r.content::jsonb; exception when others then b := jsonb_build_object('raw', left(r.content, 200)); end;
  return jsonb_build_object('status', r.status, 'body', b);
end $$;
create or replace function staging_ops.acceptance_run(p_base text) returns jsonb language plpgsql set search_path to 'nexus' as $$
declare f text := staging_ops._floor(); kb text; ks text; run text := to_char(clock_timestamp(), 'YYMMDDHH24MISS') || upper(substr(md5(random()::text), 1, 4)); res jsonb := '[]'; r jsonb; n int := 0; v_fail int;
  b1 text; b2 text; b3 text; s1 text; s2 text; j0 int; j1 int;
  used int;
begin
  select key into kb from staging_ops.tester_keys where label = 'acceptance-shipbay'; select key into ks from staging_ops.tester_keys where label = 'acceptance-souled';
  if kb is null or ks is null then return jsonb_build_object('ok', false, 'error', 'not_prepared', 'message', 'run staging_ops.acceptance_prepare() first'); end if;
  if exists (select 1 from occupancy o join locations l on l.id = o.location_id where l.warehouse = f) then return jsonb_build_object('ok', false, 'error', 'floor_not_empty', 'message', 'the acceptance run starts from an empty test floor'); end if;
  b1 := 'TEST-B-' || run || '-1'; b2 := 'TEST-B-' || run || '-2'; b3 := 'TEST-B-' || run || '-3'; s1 := 'TEST-S-' || run || '-1'; s2 := 'TEST-S-' || run || '-2';
  begin perform extensions.http_set_curlopt('CURLOPT_TIMEOUT_MS', '25000'); exception when others then null; end;
  -- helper: record one check
  -- (name, passed, what was seen)
  -- service and map
  r := staging_ops._call(p_base, 'GET', '/v1/health', null, null, null);
  res := res || jsonb_build_object('check', 'service answers', 'pass', (r ->> 'status') = '200' and r #>> '{body,service}' = 'nexus', 'seen', jsonb_build_object('status', r -> 'status', 'api', r #> '{body,api}'));
  r := staging_ops._call(p_base, 'GET', '/v1/map', kb, null, null);
  res := res || jsonb_build_object('check', 'map: test floor, version 5, checksum equals the database''s own calculation', 'pass', r #>> '{body,warehouse}' = f and r #>> '{body,map_version}' = '5' and r #>> '{body,checksum}' = _map_checksum(f) and jsonb_array_length(r #> '{body,positions}') = 70 and (r #>> '{body,test}') = 'true',
    'seen', jsonb_build_object('warehouse', r #> '{body,warehouse}', 'map_version', r #> '{body,map_version}', 'checksum', r #> '{body,checksum}', 'positions', jsonb_array_length(r #> '{body,positions}'), 'test', r #> '{body,test}'));
  r := staging_ops._call(p_base, 'GET', '/v1/map', null, null, null);
  res := res || jsonb_build_object('check', 'no key: refused', 'pass', (r ->> 'status') = '401', 'seen', r -> 'status');
  r := staging_ops._call(p_base, 'GET', '/v1/map', 'nxk_' || repeat('0', 64), null, null);
  res := res || jsonb_build_object('check', 'unknown key: refused', 'pass', (r ->> 'status') = '401', 'seen', r -> 'status');
  -- placement
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/assign', kb, jsonb_build_object('pallet', b1, 'to', 'P-10'), run || '-a1');
  select count(*) into used from occupancy o join locations l on l.id = o.location_id where l.warehouse = f and l.code = 'P-10';
  res := res || jsonb_build_object('check', 'placement: valid placement accepted, occupancy updated, journal row written', 'pass', (r ->> 'status') = '200' and r #>> '{body,location}' = 'P-10' and used = 1 and exists (select 1 from moves where warehouse = f and external_id = b1 and kind = 'assign' and result = 'ok'), 'seen', jsonb_build_object('status', r -> 'status', 'location', r #> '{body,location}', 'used', used));
  select count(*) into j0 from moves where warehouse = f;
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/assign', kb, jsonb_build_object('pallet', b1, 'to', 'P-10'), run || '-a1');
  select count(*) into j1 from moves where warehouse = f;
  res := res || jsonb_build_object('check', 'retry: same Idempotency-Key replays the recorded answer and writes no second movement', 'pass', (r ->> 'status') = '200' and (r #>> '{body,replayed}') = 'true' and j1 = j0, 'seen', jsonb_build_object('status', r -> 'status', 'replayed', r #> '{body,replayed}', 'journal_rows_added', j1 - j0));
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/assign', kb, jsonb_build_object('pallet', b1, 'to', 'P-20'), run || '-a1');
  res := res || jsonb_build_object('check', 'retry: same key with a different request is refused', 'pass', (r ->> 'status') = '409' and r #>> '{body,error}' = 'idempotency_key_reused', 'seen', jsonb_build_object('status', r -> 'status', 'error', r #> '{body,error}'));
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/assign', ks, jsonb_build_object('pallet', s1, 'to', 'P-10'), run || '-a2');
  select count(*) into used from occupancy o join locations l on l.id = o.location_id where l.warehouse = f and l.code = 'P-10';
  res := res || jsonb_build_object('check', 'placement: occupied position refused for the other company, occupancy unchanged', 'pass', (r ->> 'status') = '409' and r #>> '{body,error}' = 'location_full' and used = 1 and not exists (select 1 from occupancy o join pallets p on p.id = o.pallet_id where p.external_id = s1), 'seen', jsonb_build_object('status', r -> 'status', 'error', r #> '{body,error}', 'used', used));
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/assign', kb, jsonb_build_object('pallet', b2, 'to', 'P-99'), run || '-a3');
  res := res || jsonb_build_object('check', 'placement: unknown location refused', 'pass', (r ->> 'status') = '404' and r #>> '{body,error}' = 'location_not_found', 'seen', jsonb_build_object('status', r -> 'status', 'error', r #> '{body,error}'));
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/assign', kb, jsonb_build_object('pallet', b2, 'to', 'RCV-DOCK'), run || '-a4');
  res := res || jsonb_build_object('check', 'placement: the dock is not a storage location', 'pass', (r ->> 'status') = '409' and r #>> '{body,error}' = 'location_not_a_destination', 'seen', jsonb_build_object('status', r -> 'status', 'error', r #> '{body,error}'));
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/assign', kb, jsonb_build_object('pallet', b2, 'to', 'P-21'), null);
  res := res || jsonb_build_object('check', 'placement: no Idempotency-Key refused, nothing placed', 'pass', (r ->> 'status') = '400' and not exists (select 1 from occupancy o join pallets p on p.id = o.pallet_id where p.external_id = b2), 'seen', jsonb_build_object('status', r -> 'status', 'error', r #> '{body,error}'));
  res := res || jsonb_build_object('check', 'floor: every acceptance key is bound to the test floor and no key in this database is bound to any other floor', 'pass', not exists (select 1 from integrations where active and warehouse <> f), 'seen', (select jsonb_agg(distinct warehouse) from integrations where active));
  -- relocation
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/move', kb, jsonb_build_object('pallet', b1, 'from', 'P-10', 'to', 'P-11'), run || '-m1');
  res := res || jsonb_build_object('check', 'relocation: valid move accepted, old position released, new one occupied', 'pass', (r ->> 'status') = '200' and r #>> '{body,from}' = 'P-10' and r #>> '{body,location}' = 'P-11'
    and not exists (select 1 from occupancy o join locations l on l.id = o.location_id where l.warehouse = f and l.code = 'P-10') and exists (select 1 from occupancy o join locations l on l.id = o.location_id join pallets p on p.id = o.pallet_id where l.warehouse = f and l.code = 'P-11' and p.external_id = b1), 'seen', jsonb_build_object('status', r -> 'status', 'from', r #> '{body,from}', 'location', r #> '{body,location}'));
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/assign', ks, jsonb_build_object('pallet', s1, 'to', 'P-12'), run || '-a5');
  res := res || jsonb_build_object('check', 'placement: second company places its own pallet', 'pass', (r ->> 'status') = '200', 'seen', r -> 'status');
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/move', kb, jsonb_build_object('pallet', b1, 'from', 'P-11', 'to', 'P-12'), run || '-m2');
  res := res || jsonb_build_object('check', 'relocation: move into an occupied position refused, pallet stays where it was', 'pass', (r ->> 'status') = '409' and r #>> '{body,error}' = 'location_full'
    and exists (select 1 from occupancy o join locations l on l.id = o.location_id join pallets p on p.id = o.pallet_id where l.code = 'P-11' and p.external_id = b1) and (select count(*) from occupancy o join locations l on l.id = o.location_id where l.warehouse = f and l.code = 'P-12') = 1, 'seen', jsonb_build_object('status', r -> 'status', 'error', r #> '{body,error}'));
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/move', kb, jsonb_build_object('pallet', b1, 'from', 'P-30', 'to', 'P-13'), run || '-m3');
  res := res || jsonb_build_object('check', 'relocation: wrong source refused, occupancy unchanged', 'pass', (r ->> 'status') = '409' and r #>> '{body,error}' = 'pallet_elsewhere' and exists (select 1 from occupancy o join locations l on l.id = o.location_id join pallets p on p.id = o.pallet_id where l.code = 'P-11' and p.external_id = b1), 'seen', jsonb_build_object('status', r -> 'status', 'error', r #> '{body,error}'));
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/move', ks, jsonb_build_object('pallet', b1, 'from', 'P-11', 'to', 'P-14'), run || '-m4');
  res := res || jsonb_build_object('check', 'relocation: one company cannot move the other company''s pallet', 'pass', (r ->> 'status') = '404' and r #>> '{body,error}' = 'pallet_not_found', 'seen', jsonb_build_object('status', r -> 'status', 'error', r #> '{body,error}'));
  -- shared zone
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/assign', kb, jsonb_build_object('pallet', b3, 'to', 'RCV-OUT'), run || '-z1');
  res := res || jsonb_build_object('check', 'zone: entry without inbound/outbound refused', 'pass', (r ->> 'status') = '400' and r #>> '{body,error}' = 'zone_status_required', 'seen', jsonb_build_object('status', r -> 'status', 'error', r #> '{body,error}'));
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/assign', kb, jsonb_build_object('pallet', b3, 'to', 'RCV-OUT', 'zone_status', 'inbound'), run || '-z1');
  res := res || jsonb_build_object('check', 'zone: inbound pallet accepted', 'pass', (r ->> 'status') = '200' and r #>> '{body,zone_status}' = 'inbound', 'seen', jsonb_build_object('status', r -> 'status', 'zone_status', r #> '{body,zone_status}'));
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/assign', ks, jsonb_build_object('pallet', s2, 'to', 'RCV-OUT', 'zone_status', 'outbound'), run || '-z2');
  select count(*) into used from occupancy o join locations l on l.id = o.location_id where l.warehouse = f and l.code = 'RCV-OUT';
  res := res || jsonb_build_object('check', 'zone: both companies stand there at once', 'pass', (r ->> 'status') = '200' and used = 2, 'seen', jsonb_build_object('status', r -> 'status', 'used', used));
  r := staging_ops._call(p_base, 'GET', '/v1/occupancy', kb, null, null);
  res := res || jsonb_build_object('check', 'occupancy read: counts for both companies, never the other company''s pallet ids', 'pass', (r ->> 'status') = '200' and position(s1 in (r -> 'body')::text) = 0 and position(s2 in (r -> 'body')::text) = 0 and position(b1 in (r -> 'body')::text) > 0, 'seen', jsonb_build_object('status', r -> 'status', 'locations', jsonb_array_length(r #> '{body,locations}')));
  -- release
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/release', kb, jsonb_build_object('pallet', b1, 'from', 'P-11'), run || '-r1');
  res := res || jsonb_build_object('check', 'release: valid release accepted, position available again', 'pass', (r ->> 'status') = '200' and r #>> '{body,released_from}' = 'P-11' and not exists (select 1 from occupancy o join locations l on l.id = o.location_id where l.warehouse = f and l.code = 'P-11'), 'seen', jsonb_build_object('status', r -> 'status', 'released_from', r #> '{body,released_from}'));
  select count(*) into used from occupancy o join locations l on l.id = o.location_id where l.warehouse = f;
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/release', kb, jsonb_build_object('pallet', b1, 'from', 'P-11'), run || '-r2');
  res := res || jsonb_build_object('check', 'release: repeated release with a new key is refused and changes nothing', 'pass', (r ->> 'status') = '409' and r #>> '{body,error}' = 'pallet_not_placed' and used = (select count(*) from occupancy o join locations l on l.id = o.location_id where l.warehouse = f), 'seen', jsonb_build_object('status', r -> 'status', 'error', r #> '{body,error}'));
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/release', kb, jsonb_build_object('pallet', b1, 'from', 'P-11'), run || '-r1');
  res := res || jsonb_build_object('check', 'release: the same request re-sent with its key replays the original answer', 'pass', (r ->> 'status') = '200' and (r #>> '{body,replayed}') = 'true', 'seen', jsonb_build_object('status', r -> 'status', 'replayed', r #> '{body,replayed}'));
  r := staging_ops._call(p_base, 'POST', '/v1/pallets/release', kb, jsonb_build_object('pallet', s1, 'from', 'P-12'), run || '-r3');
  res := res || jsonb_build_object('check', 'release: a company cannot release the other company''s pallet, which stays in place', 'pass', (r ->> 'status') = '404' and exists (select 1 from occupancy o join pallets p on p.id = o.pallet_id where p.external_id = s1), 'seen', jsonb_build_object('status', r -> 'status', 'error', r #> '{body,error}'));
  -- history
  r := staging_ops._call(p_base, 'GET', '/v1/moves?pallet=' || b1, kb, null, null);
  res := res || jsonb_build_object('check', 'history: the pallet''s movements are traceable in order, refusals included', 'pass', (r ->> 'status') = '200' and (select jsonb_agg(m ->> 'result' order by (m ->> 'id')::bigint) from jsonb_array_elements(r #> '{body,moves}') m) = '["ok", "ok", "location_full", "pallet_elsewhere", "ok", "pallet_not_placed"]'::jsonb,
    'seen', (select jsonb_agg(jsonb_build_array(m -> 'kind', m -> 'from', m -> 'to', m -> 'result') order by (m ->> 'id')::bigint) from jsonb_array_elements(r #> '{body,moves}') m));
  r := staging_ops._call(p_base, 'GET', '/v1/changes?after=0', ks, null, null);
  res := res || jsonb_build_object('check', 'change feed: the other company sees that positions changed, not the pallet ids', 'pass', (r ->> 'status') = '200' and position(b1 in (r -> 'body')::text) = 0 and jsonb_array_length(r #> '{body,changes}') > 0, 'seen', jsonb_build_object('status', r -> 'status', 'changes', jsonb_array_length(r #> '{body,changes}')));
  -- leave the floor empty, retire the throwaway keys
  perform staging_ops._call(p_base, 'POST', '/v1/pallets/release', ks, jsonb_build_object('pallet', s1, 'from', 'P-12'), run || '-c1');
  perform staging_ops._call(p_base, 'POST', '/v1/pallets/release', kb, jsonb_build_object('pallet', b3, 'from', 'RCV-OUT'), run || '-c2');
  perform staging_ops._call(p_base, 'POST', '/v1/pallets/release', ks, jsonb_build_object('pallet', s2, 'from', 'RCV-OUT'), run || '-c3');
  select count(*) into used from occupancy o join locations l on l.id = o.location_id where l.warehouse = f;
  res := res || jsonb_build_object('check', 'cleanup: test floor empty again', 'pass', used = 0, 'seen', used);
  -- the throwaway keys are switched off here; that only takes effect for the service once this run has finished, so the
  -- refusal of a switched-off key is checked by the separate third call, acceptance_closed(), which also removes the stored copies
  perform staging_ops.revoke_key('acceptance-shipbay'); perform staging_ops.revoke_key('acceptance-souled');
  select count(*) filter (where not (x ->> 'pass')::boolean) into v_fail from jsonb_array_elements(res) x; n := jsonb_array_length(res);
  insert into staging_ops.acceptance_runs (passed, failed, results) values (n - v_fail, v_fail, res);
  return jsonb_build_object('ok', v_fail = 0, 'checks', n, 'passed', n - v_fail, 'failed', v_fail, 'failures', (select coalesce(jsonb_agg(x), '[]') from jsonb_array_elements(res) x where not (x ->> 'pass')::boolean), 'results', res);
end $$;
create or replace function staging_ops.acceptance_closed(p_base text) returns jsonb language plpgsql set search_path to 'nexus' as $$
declare k record; res jsonb := '[]'; r jsonb;
begin
  if exists (select 1 from integrations where source_system like 'acceptance-%' and active) then return jsonb_build_object('ok', false, 'error', 'still_active', 'message', 'run staging_ops.acceptance_run first'); end if;
  for k in select label, key from staging_ops.tester_keys order by label loop
    r := staging_ops._call(p_base, 'GET', '/v1/map', k.key, null, null);
    res := res || jsonb_build_object('check', 'a switched-off key is refused (' || k.label || ')', 'pass', (r ->> 'status') = '401', 'seen', r -> 'status');
  end loop;
  delete from staging_ops.tester_keys;
  return jsonb_build_object('ok', jsonb_array_length(res) > 0 and not exists (select 1 from jsonb_array_elements(res) x where not (x ->> 'pass')::boolean), 'results', res, 'stored_copies_left', (select count(*) from staging_ops.tester_keys));
end $$;
revoke all on all functions in schema staging_ops from public;
