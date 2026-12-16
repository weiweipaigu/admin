-- Phase 3.0.1: independent homepage text drafts and published versions.
-- Run once in Supabase SQL Editor after reviewing. Existing media tables untouched.
begin;
create table public.site_text_versions (
 id bigint generated always as identity primary key,
 manifest jsonb not null check(jsonb_typeof(manifest)='object'),
 published_at timestamptz not null default now(),
 published_by uuid references auth.users(id) on delete set null,
 restored_from bigint references public.site_text_versions(id)
);
create table public.site_text_draft (
 singleton boolean primary key default true check(singleton),
 revision bigint not null default 0,
 manifest jsonb not null default '{}'::jsonb check(jsonb_typeof(manifest)='object')
);
create table public.site_text_live (
 singleton boolean primary key default true check(singleton),
 version_id bigint not null references public.site_text_versions(id),
 manifest jsonb not null check(jsonb_typeof(manifest)='object')
);
alter table public.site_text_versions enable row level security;
alter table public.site_text_draft enable row level security;
alter table public.site_text_live enable row level security;
revoke all on public.site_text_versions,public.site_text_draft,public.site_text_live from public,anon,authenticated;
grant select on public.site_text_versions,public.site_text_draft to authenticated;
grant select on public.site_text_live to anon,authenticated;
create policy site_text_versions_admin on public.site_text_versions for select to authenticated using(public.site_media_is_admin());
create policy site_text_draft_admin on public.site_text_draft for select to authenticated using(public.site_media_is_admin());
create policy site_text_live_public on public.site_text_live for select to anon,authenticated using(true);
insert into public.site_text_draft(singleton) values(true);
with v as (insert into public.site_text_versions(manifest) values('{}'::jsonb) returning id,manifest)
insert into public.site_text_live(singleton,version_id,manifest) select true,id,manifest from v;
create function public.site_text_save(p_manifest jsonb,p_revision bigint) returns bigint
language plpgsql security definer set search_path='' as $$
declare k text; val jsonb; lim integer; rev bigint;
limits constant jsonb := '{"hero_title":100,"hero_description":500,"journal_title":100,"journal_description":500,"wildlife_title":100,"forest_title":100,"forest_description":500,"service_title":100,"service_description":500,"family_title":100,"family_description":500,"night_title":100,"night_description":500,"education_title":100,"education_description":500,"routes_title":100,"about_title":100,"about_description":500,"cta_title":100,"cta_description":500,"partners_title":100}'::jsonb;
begin
 if not public.site_media_is_admin() then raise exception 'Forbidden' using errcode='42501'; end if;
 if p_manifest is null or jsonb_typeof(p_manifest)<>'object' then raise exception 'Invalid manifest'; end if;
 for k,val in select key,value from jsonb_each(p_manifest) loop
  lim := (limits->>k)::integer;
  if lim is null or jsonb_typeof(val)<>'string' or length(btrim(val#>>'{}'))=0 or length(val#>>'{}')>lim then raise exception 'Invalid text field: %',k; end if;
 end loop;
 update public.site_text_draft set manifest=p_manifest,revision=revision+1 where singleton and revision=p_revision returning revision into rev;
 if not found then raise exception 'Draft changed; reload'; end if;
 return rev;
end $$;
create function public.site_text_publish(p_revision bigint) returns bigint
language plpgsql security definer set search_path='' as $$
declare m jsonb; v bigint; rev bigint;
begin
 if not public.site_media_is_admin() then raise exception 'Forbidden' using errcode='42501'; end if;
 select manifest,revision into m,rev from public.site_text_draft where singleton for update;
 if not found or rev is distinct from p_revision then raise exception 'Draft changed; reload'; end if;
 insert into public.site_text_versions(manifest,published_by) values(m,auth.uid()) returning id into v;
 update public.site_text_live set version_id=v,manifest=m where singleton;
 update public.site_text_draft set revision=revision+1 where singleton;
 return v;
end $$;
create function public.site_text_restore(p_version bigint,p_revision bigint) returns bigint
language plpgsql security definer set search_path='' as $$
declare m jsonb; v bigint; rev bigint;
begin
 if not public.site_media_is_admin() then raise exception 'Forbidden' using errcode='42501'; end if;
 select revision into rev from public.site_text_draft where singleton for update;
 if not found or rev is distinct from p_revision then raise exception 'Draft changed; reload'; end if;
 select manifest into m from public.site_text_versions where id=p_version;
 if not found then raise exception 'Unknown version'; end if;
 insert into public.site_text_versions(manifest,published_by,restored_from) values(m,auth.uid(),p_version) returning id into v;
 update public.site_text_live set version_id=v,manifest=m where singleton;
 update public.site_text_draft set manifest=m,revision=revision+1 where singleton;
 return v;
end $$;
revoke all on function public.site_text_save(jsonb,bigint),public.site_text_publish(bigint),public.site_text_restore(bigint,bigint) from public,anon,authenticated;
grant execute on function public.site_text_save(jsonb,bigint),public.site_text_publish(bigint),public.site_text_restore(bigint,bigint) to authenticated;
commit;
