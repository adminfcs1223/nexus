-- Owner instruction 2026-11-29: the right pallet bank on HILLSBOROUGH is two rows of 13, not 15. P-14, P-15, P-29 and P-30
-- (the end next to staging; owner confirms all four are empty) are retired: off the map, not usable as a destination.
-- Their rows and their movement history stay. Nothing else on the map moves: 62 pallet positions, 2 staging, RCV-OUT, the dock.
do $$ begin
  if exists (select 1 from nexus.occupancy o join nexus.locations l on l.id = o.location_id where l.warehouse = 'HILLSBOROUGH' and l.code in ('P-14', 'P-15', 'P-29', 'P-30')) then
    raise exception 'one of P-14, P-15, P-29, P-30 holds a pallet in Nexus; nothing was changed';
  end if;
end $$;
update nexus.locations set status = 'unavailable', status_reason = 'Retired 2026-11-29: position removed from the floor (owner).', map_block = null, map_x = null, map_y = null, updated_at = now(), updated_by = 'claude:map-v6'
where warehouse = 'HILLSBOROUGH' and code in ('P-14', 'P-15', 'P-29', 'P-30') and map_block is not null;
update nexus.warehouses set map_version = 6,
  layout = jsonb_set(layout, '{blocks}', (select jsonb_agg(case when b ->> 'key' = 'inbound' then jsonb_set(b, '{y}', '[1, 13]') else b end order by o) from jsonb_array_elements(layout -> 'blocks') with ordinality t(b, o)))
where code = 'HILLSBOROUGH' and map_version = 5;
insert into nexus.change_log (warehouse, kind) select 'HILLSBOROUGH', 'map_changed' where not exists (select 1 from nexus.audit_log where action = 'positions_retired' and warehouse = 'HILLSBOROUGH' and target = 'P-14,P-15,P-29,P-30');
insert into nexus.audit_log (actor, action, warehouse, target, after) select 'claude:map-v6', 'positions_retired', 'HILLSBOROUGH', 'P-14,P-15,P-29,P-30', jsonb_build_object('map_version', 6, 'authority', 'owner instruction 2026-11-29: right bank is two rows of 13; all four confirmed empty')
where not exists (select 1 from nexus.audit_log where action = 'positions_retired' and warehouse = 'HILLSBOROUGH' and target = 'P-14,P-15,P-29,P-30');
