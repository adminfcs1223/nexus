-- Nexus TEST environment (separate database). Run after 001..014 on a NEW, empty Nexus database. Never on the live one.
-- Brings HILLSBOROUGH-TEST to the same map as the real floor (version 5: 66 positions, 2 staging, RCV-OUT, the dock), opens it
-- for fictional pallets, and leaves the real floor's name as a locked, empty, keyless reference that nothing can move on.
-- The map is not typed in here: it is the definition the migrations themselves build for HILLSBOROUGH (002 + 014), copied row
-- for row, so the checksum is whatever the real algorithm (nexus._map_checksum) computes from it.
do $$ begin
  if exists (select 1 from nexus.warehouses where code = 'HILLSBOROUGH' and (moves_enabled or occupancy_state <> 'not_initialized'))
     or exists (select 1 from nexus.pallets where warehouse = 'HILLSBOROUGH') or exists (select 1 from nexus.integrations where warehouse = 'HILLSBOROUGH') then
    raise exception 'This database holds a live HILLSBOROUGH floor. The test-environment setup does not run here.';
  end if;
end $$;
insert into nexus.companies (code, name) select v.code, v.name from (values ('SOULED', 'Souled Worldwide'), ('SHIPBAY', 'ShipBay3PL')) v(code, name) where not exists (select 1 from nexus.companies c where c.code = v.code);
insert into nexus.locations (code, kind, warehouse, zone, aisle, bay, level, position, capacity, status, status_reason, restrictions, map_block, map_col, map_row, map_x, map_y, capacity_spec, updated_by)
select l.code, l.kind, 'HILLSBOROUGH-TEST', l.zone, l.aisle, l.bay, l.level, l.position, l.capacity, l.status, l.status_reason, l.restrictions, l.map_block, l.map_col, l.map_row, l.map_x, l.map_y, l.capacity_spec, 'staging-setup'
from nexus.locations l where l.warehouse = 'HILLSBOROUGH' and not exists (select 1 from nexus.locations t where t.warehouse = 'HILLSBOROUGH-TEST' and t.code = l.code);
update nexus.warehouses t set layout = r.layout, landmarks = r.landmarks, map_version = r.map_version, moves_enabled = true
from nexus.warehouses r where r.code = 'HILLSBOROUGH' and t.code = 'HILLSBOROUGH-TEST';
update nexus.warehouses set name = 'Hillsborough (reference only: the live floor is not in this database)' where code = 'HILLSBOROUGH';
do $$ declare a text := nexus._map_checksum('HILLSBOROUGH'); b text := nexus._map_checksum('HILLSBOROUGH-TEST'); begin
  if a is distinct from b then raise exception 'the test floor map does not match the reference map (% vs %)', b, a; end if;
end $$;
