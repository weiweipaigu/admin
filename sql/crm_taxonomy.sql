begin;
create table public.crm_taxonomy (
 id bigint generated always as identity primary key,
 kind text not null check(kind in ('tags','groups')),
 name text not null check(name=btrim(name) and char_length(name) between 1 and 60),
 updated_at timestamptz not null default now(),
 updated_by uuid not null default auth.uid(),
 unique(kind,name)
);
alter table public.crm_taxonomy enable row level security;
revoke all on public.crm_taxonomy from public,anon,authenticated;
grant select,insert on public.crm_taxonomy to authenticated;
grant usage on sequence public.crm_taxonomy_id_seq to authenticated;
create policy crm_taxonomy_read on public.crm_taxonomy for select to authenticated using ((select public.site_media_is_admin()));
create policy crm_taxonomy_insert on public.crm_taxonomy for insert to authenticated with check ((select public.site_media_is_admin()) and updated_by=auth.uid());
-- Existing tags/groups remain in profiles and are offered by the UI; seed the dictionary with existing values.
insert into public.crm_taxonomy(kind,name,updated_by)
select distinct x.kind,btrim(x.name),a.user_id
from public.crm_profiles p cross join lateral (
 select 'tags'::text as kind,unnest(p.tags) as name union all select 'groups'::text,unnest(p.groups)
) x cross join lateral (select user_id from public.site_media_admins order by user_id limit 1) a
where char_length(btrim(x.name)) between 1 and 60
on conflict(kind,name) do nothing;
create trigger crm_taxonomy_stamp before insert on public.crm_taxonomy for each row execute function public.crm_stamp_update();
commit;
