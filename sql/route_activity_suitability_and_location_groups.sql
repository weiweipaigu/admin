-- Applied to production on 2026-12-24 Asia/Taipei. Recorded here for schema history; do not rerun on the same database.
alter table public.routes
 add column if not exists additional_event_types text[] not null default '{}',
 add column if not exists route_group_key text;
alter table public.routes
 add constraint routes_additional_event_types_valid check (
  additional_event_types <@ array['family_day','night','adult','special']::text[]
  and array_position(additional_event_types,null::text) is null
 ),
 add constraint routes_group_key_valid check (route_group_key is null or route_group_key ~ '^route-[1-9][0-9]*$');
update public.routes set route_group_key=case
 when id in (8,27) then 'route-8'
 when id in (11,25) then 'route-11'
 when id in (34,26) then 'route-34'
 end
where id in (8,27,11,25,34,26) and route_group_key is null;
comment on column public.routes.additional_event_types is 'Additional public suitability tags. event_type remains the primary template and actual event type.';
comment on column public.routes.route_group_key is 'Optional stable same-location group key; null uses route-{id}. Does not change event associations.';
notify pgrst,'reload schema';
