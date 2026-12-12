-- Phase 1: additive site media foundation. Run once in Supabase SQL Editor as owner.
-- Public bucket: uploaded drafts are not confidential; only published manifest selects displayed assets.
-- No changes to existing booking, route, email, or auth tables/policies.
begin;
create table public.site_media_admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);
alter table public.site_media_admins enable row level security;
revoke all on public.site_media_admins from public, anon, authenticated;
do $$
declare n integer;
begin
  insert into public.site_media_admins(user_id)
  select id from auth.users where lower(email) = 'wesker.hung@outlook.com' and email_confirmed_at is not null;
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'Expected exactly one verified administrator account'; end if;
end $$;
create function public.site_media_is_admin() returns boolean
language sql stable security definer set search_path = ''
as $$ select exists(select 1 from public.site_media_admins where user_id = auth.uid()) $$;
revoke all on function public.site_media_is_admin() from public, anon, authenticated;
grant execute on function public.site_media_is_admin() to authenticated;
create table public.site_media_slots (
  slot_key text primary key,
  media_kind text not null check (media_kind in ('image','video')),
  draft_path text,
  check (draft_path is null or draft_path ~ '^[a-zA-Z0-9/_-]+[.](webp|png|jpg|jpeg|mp4)$')
);
insert into public.site_media_slots(slot_key,media_kind) values
('assets/01_HERO/field-trip.webp', 'image'),
('assets/01_HERO/fireflies.webp', 'image'),
('assets/01_HERO/intro.mp4', 'video'),
('assets/01_HERO/rabbit.webp', 'image'),
('assets/01_HERO/road-bird.webp', 'image'),
('assets/02_Wildlife/wildlife-01.webp', 'image'),
('assets/02_Wildlife/wildlife-02.webp', 'image'),
('assets/02_Wildlife/wildlife-03.webp', 'image'),
('assets/02_Wildlife/wildlife-04.webp', 'image'),
('assets/02_Wildlife/wildlife-05.webp', 'image'),
('assets/02_Wildlife/wildlife-06.webp', 'image'),
('assets/02_Wildlife/wildlife-07.webp', 'image'),
('assets/02_Wildlife/wildlife-08.webp', 'image'),
('assets/02_Wildlife/wildlife-09.webp', 'image'),
('assets/02_Wildlife/wildlife-10.webp', 'image'),
('assets/02_Wildlife/wildlife-11.webp', 'image'),
('assets/03_family/family-01.webp', 'image'),
('assets/03_family/family-02.webp', 'image'),
('assets/03_family/family-03.webp', 'image'),
('assets/03_family/family-04.webp', 'image'),
('assets/03_family/family-05.webp', 'image'),
('assets/03_family/family-06.webp', 'image'),
('assets/03_family/family-07.webp', 'image'),
('assets/03_family/family-08.webp', 'image'),
('assets/03_family/family-09.webp', 'image'),
('assets/03_family/family-10.webp', 'image'),
('assets/03_family/family-11.webp', 'image'),
('assets/04_night/night-01.webp', 'image'),
('assets/04_night/night-02.webp', 'image'),
('assets/04_night/night-03.webp', 'image'),
('assets/04_night/night-04.webp', 'image'),
('assets/04_night/night-05.webp', 'image'),
('assets/04_night/night-06.webp', 'image'),
('assets/04_night/night-07.webp', 'image'),
('assets/05_education/education-01.webp', 'image'),
('assets/05_education/education-02.webp', 'image'),
('assets/05_education/education-03.webp', 'image'),
('assets/05_education/education-04.webp', 'image'),
('assets/06_about/about-01.webp', 'image'),
('assets/06_about/about-02.webp', 'image'),
('assets/06_about/about-03.webp', 'image'),
('assets/06_about/about-04.webp', 'image'),
('assets/06_about/about-05.webp', 'image'),
('assets/06_about/about-06.webp', 'image'),
('assets/06_about/about-07.webp', 'image'),
('assets/07_Logo/logo.webp', 'image');
create table public.site_media_versions (
  id bigint generated always as identity primary key,
  manifest jsonb not null check (jsonb_typeof(manifest)='object'),
  published_at timestamptz not null default now(),
  published_by uuid references auth.users(id) on delete set null,
  restored_from bigint references public.site_media_versions(id)
);
create table public.site_media_live (
  singleton boolean primary key default true check(singleton),
  version_id bigint not null references public.site_media_versions(id),
  manifest jsonb not null check(jsonb_typeof(manifest)='object'),
  published_at timestamptz not null default now()
);
alter table public.site_media_slots enable row level security;
alter table public.site_media_versions enable row level security;
alter table public.site_media_live enable row level security;
revoke all on public.site_media_slots,public.site_media_versions,public.site_media_live from public,anon,authenticated;
grant select on public.site_media_slots,public.site_media_versions to authenticated;
grant select on public.site_media_live to anon,authenticated;
create policy site_media_slots_admin_read on public.site_media_slots for select to authenticated using(public.site_media_is_admin());
create policy site_media_versions_admin_read on public.site_media_versions for select to authenticated using(public.site_media_is_admin());
create policy site_media_live_public_read on public.site_media_live for select to anon,authenticated using(true);
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('site-media','site-media',true,15728640,array['image/webp','image/png','image/jpeg','video/mp4']);
create policy site_media_admin_insert on storage.objects for insert to authenticated
with check(bucket_id='site-media' and public.site_media_is_admin()
 and name ~ '^[a-zA-Z0-9/_-]+[.](webp|png|jpg|jpeg|mp4)$');
create policy site_media_admin_read on storage.objects for select to authenticated
using(bucket_id='site-media' and public.site_media_is_admin());
-- Intentionally no UPDATE or DELETE policy for new objects: immutable URLs preserve rollback.
-- Existing broader storage policies must be inspected before enabling any uploader.
with v as (insert into public.site_media_versions(manifest) values('{}'::jsonb) returning id,manifest,published_at)
insert into public.site_media_live(singleton,version_id,manifest,published_at)
select true,id,manifest,published_at from v;
create function public.site_media_set_draft(p_slot text,p_path text) returns void
language plpgsql security definer set search_path=''
as $$
declare k text;
begin
 if not public.site_media_is_admin() then raise exception 'Forbidden' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(641092026);
 select media_kind into k from public.site_media_slots where slot_key=p_slot;
 if not found then raise exception 'Unknown slot'; end if;
 if p_path is not null then
   if not exists(select 1 from storage.objects where bucket_id='site-media' and name=p_path
     and ((k='video' and p_path ~ '[.]mp4$' and metadata->>'mimetype'='video/mp4') or
     (k='image' and p_path ~ '[.](webp|png|jpg|jpeg)$' and metadata->>'mimetype' in ('image/webp','image/png','image/jpeg'))))
   then raise exception 'Missing or invalid media object'; end if;
 end if;
 update public.site_media_slots set draft_path=p_path where slot_key=p_slot;
end $$;
create function public.site_media_publish() returns bigint
language plpgsql security definer set search_path=''
as $$
declare m jsonb; v bigint;
begin
 if not public.site_media_is_admin() then raise exception 'Forbidden' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(641092026);
 if exists(select 1 from public.site_media_slots s where s.draft_path is not null
 and not exists(select 1 from storage.objects o where o.bucket_id='site-media' and o.name=s.draft_path))
 then raise exception 'Missing media; nothing published'; end if;
 select coalesce(jsonb_object_agg(slot_key,draft_path) filter(where draft_path is not null),'{}'::jsonb) into m from public.site_media_slots;
 insert into public.site_media_versions(manifest,published_by) values(m,auth.uid()) returning id into v;
 update public.site_media_live set version_id=v,manifest=m,published_at=now() where singleton;
 return v;
end $$;
create function public.site_media_restore(p_version bigint) returns bigint
language plpgsql security definer set search_path=''
as $$
declare m jsonb; v bigint;
begin
 if not public.site_media_is_admin() then raise exception 'Forbidden' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(641092026);
 select manifest into m from public.site_media_versions where id=p_version;
 if not found then raise exception 'Unknown version'; end if;
 if exists(select 1 from jsonb_each_text(m) x where not exists(select 1 from storage.objects o where o.bucket_id='site-media' and o.name=x.value))
 then raise exception 'Missing media; nothing restored'; end if;
 update public.site_media_slots set draft_path=m->>slot_key where slot_key is not null;
 insert into public.site_media_versions(manifest,published_by,restored_from) values(m,auth.uid(),p_version) returning id into v;
 update public.site_media_live set version_id=v,manifest=m,published_at=now() where singleton;
 return v;
end $$;
revoke all on function public.site_media_set_draft(text,text),public.site_media_publish(),public.site_media_restore(bigint) from public,anon,authenticated;
grant execute on function public.site_media_set_draft(text,text),public.site_media_publish(),public.site_media_restore(bigint) to authenticated;
commit;
