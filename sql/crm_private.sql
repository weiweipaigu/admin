begin;
create table public.crm_profiles (
 identity_key text primary key check(char_length(identity_key) between 1 and 1000),
 rating smallint check(rating between 1 and 3),
 tags text[] not null default '{}' check(cardinality(tags)<=30),
 groups text[] not null default '{}' check(cardinality(groups)<=30),
 updated_at timestamptz not null default now(),
 updated_by uuid not null default auth.uid()
);
create table public.crm_registration_notes (
 registration_id bigint primary key references public.registrations(id) on delete cascade,
 note text not null check(char_length(note)<=2000),
 updated_at timestamptz not null default now(),
 updated_by uuid not null default auth.uid()
);
alter table public.crm_profiles enable row level security;
alter table public.crm_registration_notes enable row level security;
revoke all on public.crm_profiles,public.crm_registration_notes from public,anon,authenticated;
grant select,insert,update,delete on public.crm_profiles,public.crm_registration_notes to authenticated;
create policy crm_profiles_admin on public.crm_profiles for all to authenticated
 using ((select public.site_media_is_admin())) with check ((select public.site_media_is_admin()) and updated_by=auth.uid());
create policy crm_notes_admin on public.crm_registration_notes for all to authenticated
 using ((select public.site_media_is_admin())) with check ((select public.site_media_is_admin()) and updated_by=auth.uid());
create function public.crm_stamp_update() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 new.updated_at:=now(); new.updated_by:=auth.uid(); return new;
end; $$;
revoke all on function public.crm_stamp_update() from public,anon,authenticated;
create trigger crm_profiles_stamp before insert or update on public.crm_profiles for each row execute function public.crm_stamp_update();
create trigger crm_notes_stamp before insert or update on public.crm_registration_notes for each row execute function public.crm_stamp_update();
commit;
