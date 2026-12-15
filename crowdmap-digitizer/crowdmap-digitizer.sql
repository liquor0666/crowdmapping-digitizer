-- ============================================================================
-- Supabase SQL Setup
-- ============================================================================

-- 1. Spatial extension & core tables
create extension if not exists postgis;

create table if not exists public.task_grids (
  grid_id text primary key,
  geom geometry(Polygon, 4326) not null,
  pass_count int default 0,
  status text default 'available',
  locked_by text,
  locked_until timestamptz,
  last_mapper_id text
);

create index if not exists idx_task_grids_geom on public.task_grids using gist (geom);

create table if not exists public.grid_mode_lock (
  id int primary key,
  active_by text,
  locked_until timestamptz
);

insert into public.grid_mode_lock (id, active_by, locked_until)
values (1, null, null)
on conflict (id) do nothing;

create table if not exists public.digitized_features (
  id uuid primary key default gen_random_uuid(),
  grid_id text references public.task_grids(grid_id),
  mapper_id text not null,
  pass_number int not null,
  feature_class text,
  notes text,
  geom geometry(Geometry, 4326) not null,
  created_at timestamptz default now()
);

create index if not exists idx_digitized_geom on public.digitized_features using gist (geom);

create or replace view public.validated_master_layer as
select df.*
from public.digitized_features df
join public.task_grids tg on df.grid_id = tg.grid_id
where tg.status = 'validated' and df.pass_number = 1;

-- 2. Grid Mode & lock management functions
create or replace function public.enter_grid_mode(p_mapper_id text)
returns table (
  allowed boolean,
  active_user text,
  grid_count int
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_grids int;
begin
  update public.grid_mode_lock
  set active_by = null,
      locked_until = null
  where id = 1
    and locked_until is not null
    and locked_until < now();

  update public.task_grids
  set status = 'available',
      locked_by = null,
      locked_until = null
  where status = 'locked'
    and locked_until is not null
    and locked_until < now();

  insert into public.grid_mode_lock (id, active_by, locked_until)
  values (1, p_mapper_id, now() + interval '3 minutes')
  on conflict (id) do update
    set active_by = excluded.active_by,
        locked_until = excluded.locked_until;

  select count(*)::int into v_grids from public.task_grids;

  return query
  select true, p_mapper_id, v_grids;
end;
$$;

create or replace function public.exit_grid_mode(p_mapper_id text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.grid_mode_lock
  set active_by = null,
      locked_until = null
  where id = 1
    and (
      active_by = p_mapper_id
      or active_by is null
      or locked_until is null
      or locked_until < now()
    );
end;
$$;

create or replace function public.release_grid_lock(
  p_grid_id text,
  p_mapper_id text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.task_grids
  set status = 'available',
      locked_by = null,
      locked_until = null,
      last_mapper_id = coalesce(p_mapper_id, last_mapper_id)
  where grid_id = p_grid_id
    and status = 'locked';
end;
$$;

create or replace function public.release_user_stale_locks(
  p_mapper_id text
)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  released_count int;
begin
  update public.task_grids
  set status = 'available',
      locked_by = null,
      locked_until = null,
      last_mapper_id = coalesce(last_mapper_id, p_mapper_id)
  where status = 'locked'
    and (
      locked_until is null
      or locked_until < now()
      or locked_by = p_mapper_id
      or last_mapper_id = p_mapper_id
    );

  get diagnostics released_count = row_count;
  return released_count;
end;
$$;

drop function if exists public.claim_specific_grid(text, text);

create or replace function public.claim_specific_grid(
  p_grid_id text,
  p_mapper_id text
)
returns table (
  grid_id text,
  geojson text,
  pass_number int,
  last_mapper_id text
)
language plpgsql
security definer
set search_path = public
as $$
begin
  return query
  update public.task_grids g
  set status = 'locked',
      locked_by = p_mapper_id,
      locked_until = now() + interval '2 hours',
      last_mapper_id = coalesce(g.last_mapper_id, p_mapper_id)
  where g.grid_id = p_grid_id
    and g.status = 'available'
  returning
    g.grid_id,
    st_asgeojson(g.geom)::text as geojson,
    coalesce(g.pass_count, 1)::int as pass_number,
    g.last_mapper_id;
end;
$$;

-- 3. Simple grid naming ("Grid 1", "Grid 2", ...)
drop function if exists public.create_grids_from_corners(text, text, integer, integer);

create or replace function public.create_grids_from_corners(
  p_mapper_id text,
  p_geojson_poly text,
  p_rows int,
  p_cols int
)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  v_poly geometry;
  v_minx double precision;
  v_miny double precision;
  v_maxx double precision;
  v_maxy double precision;
  v_dx double precision;
  v_dy double precision;
  r int;
  c int;
  v_cell geometry;
  v_seq int := 0;
  v_inserted int := 0;
  v_grid_name text;
begin
  update public.task_grids
  set status = 'available', locked_by = null, locked_until = null
  where status = 'locked' and locked_until is not null and locked_until < now();

  select coalesce(
    max(
      case
        when grid_id ~ '^Grid [0-9]+$' then substring(grid_id from '^Grid ([0-9]+)$')::int
        else 0
      end
    ),
    0
  )
  into v_seq
  from public.task_grids;

  v_poly := st_geomfromgeojson(p_geojson_poly);
  if st_srid(v_poly) = 0 then
    v_poly := st_setsrid(v_poly, 4326);
  end if;

  v_minx := st_xmin(v_poly);
  v_miny := st_ymin(v_poly);
  v_maxx := st_xmax(v_poly);
  v_maxy := st_ymax(v_poly);

  v_dx := (v_maxx - v_minx) / p_cols;
  v_dy := (v_maxy - v_miny) / p_rows;

  for r in 0..(p_rows - 1) loop
    for c in 0..(p_cols - 1) loop
      v_seq := v_seq + 1;
      v_grid_name := 'Grid ' || v_seq::text;

      v_cell := st_makeenvelope(
        v_minx + c * v_dx,
        v_miny + r * v_dy,
        v_minx + (c + 1) * v_dx,
        v_miny + (r + 1) * v_dy,
        4326
      );

      insert into public.task_grids (grid_id, geom, status)
      values (v_grid_name, v_cell, 'available');

      v_inserted := v_inserted + 1;
    end loop;
  end loop;

  return v_inserted;
end;
$$;

-- 4. Submission & 2-pass IoU check
create or replace function public.submit_grid_work(
  p_grid_id text,
  p_mapper_id text,
  p_features jsonb
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_pass int;
  v_iou numeric;
  v_geom1 geometry;
  v_geom2 geometry;
  item jsonb;
begin
  select pass_count + 1 into v_pass from public.task_grids where grid_id = p_grid_id;

  for item in select * from jsonb_array_elements(p_features)
  loop
    insert into public.digitized_features (grid_id, mapper_id, pass_number, feature_class, notes, geom)
    values (
      p_grid_id,
      p_mapper_id,
      v_pass,
      item->'properties'->>'feature_class',
      item->'properties'->>'notes',
      st_setsrid(st_geomfromgeojson(item->>'geometry'), 4326)
    );
  end loop;

  if v_pass = 1 then
    update public.task_grids
    set pass_count = 1, status = 'available', locked_by = null, locked_until = null
    where grid_id = p_grid_id;
    return 'Pass 1 recorded. Grid queued for independent Pass 2 peer check.';
  else
    select st_union(geom) into v_geom1 from public.digitized_features where grid_id = p_grid_id and pass_number = 1;
    select st_union(geom) into v_geom2 from public.digitized_features where grid_id = p_grid_id and pass_number = 2;

    v_geom1 := st_buffer(v_geom1, 0.00001);
    v_geom2 := st_buffer(v_geom2, 0.00001);

    v_iou := coalesce(st_area(st_intersection(v_geom1, v_geom2)) / nullif(st_area(st_union(v_geom1, v_geom2)), 0), 0);

    if v_iou >= 0.80 then
      update public.task_grids set pass_count = 2, status = 'validated', locked_by = null, locked_until = null where grid_id = p_grid_id;
      return 'Auto-Validated! Peer agreement (IoU): ' || round(v_iou * 100, 1) || '%';
    else
      update public.task_grids set pass_count = 2, status = 'needs_tiebreaker', locked_by = null, locked_until = null where grid_id = p_grid_id;
      return 'Low peer agreement (' || round(v_iou * 100, 1) || '%). Flagged for tie-breaker pass.';
    end if;
  end if;
end;
$$;

-- 5. Security & execute permissions
alter table public.task_grids enable row level security;
alter table public.digitized_features enable row level security;

grant execute on function public.enter_grid_mode(text) to anon, authenticated;
grant execute on function public.exit_grid_mode(text) to anon, authenticated;
grant execute on function public.release_grid_lock(text, text) to anon, authenticated;
grant execute on function public.release_user_stale_locks(text) to anon, authenticated;
grant execute on function public.claim_specific_grid(text, text) to anon, authenticated;
grant execute on function public.create_grids_from_corners(text, text, int, int) to anon, authenticated;
grant execute on function public.submit_grid_work(text, text, jsonb) to anon, authenticated;