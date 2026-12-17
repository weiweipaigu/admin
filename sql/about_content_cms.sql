-- About independent CMS; photos remain in GitHub. Run once.
begin;
create table public.about_content_versions (
 id bigint generated always as identity primary key,
 manifest jsonb not null check(jsonb_typeof(manifest)='object'),
 published_at timestamptz not null default now(),
 published_by uuid references auth.users(id) on delete set null,
 restored_from bigint references public.about_content_versions(id)
);
create table public.about_content_draft (
 singleton boolean primary key default true check(singleton),
 revision bigint not null default 0,
 manifest jsonb not null default '{}'::jsonb check(jsonb_typeof(manifest)='object')
);
create table public.about_content_live (
 singleton boolean primary key default true check(singleton),
 version_id bigint not null references public.about_content_versions(id),
 manifest jsonb not null check(jsonb_typeof(manifest)='object')
);
alter table public.about_content_versions enable row level security;
alter table public.about_content_draft enable row level security;
alter table public.about_content_live enable row level security;
revoke all on public.about_content_versions,public.about_content_draft,public.about_content_live from public,anon,authenticated;
grant select on public.about_content_versions,public.about_content_draft to authenticated;
grant select on public.about_content_live to anon,authenticated;
create policy about_content_versions_admin on public.about_content_versions for select to authenticated using(public.site_media_is_admin());
create policy about_content_draft_admin on public.about_content_draft for select to authenticated using(public.site_media_is_admin());
create policy about_content_live_public on public.about_content_live for select to anon,authenticated using(true);
insert into public.about_content_draft(singleton) values(true);
with v as (insert into public.about_content_versions(manifest) values('{}'::jsonb) returning id,manifest)
insert into public.about_content_live(singleton,version_id,manifest) select true,id,manifest from v;
create function public.about_content_save(p_manifest jsonb,p_revision bigint) returns bigint
language plpgsql security definer set search_path='' as $$
declare k text; val jsonb; lim integer; rev bigint;
limits constant jsonb := '{"name":100,"role":120,"intro_1":1000,"intro_2":1000,"highlight_1_title":60,"highlight_2_title":60,"highlight_3_title":60,"highlight_4_title":60,"highlight_1_description":200,"highlight_2_description":200,"highlight_3_description":200,"highlight_4_description":200,"services_title":100,"services_intro":1000,"story_title":100,"story_intro":1000,"experience_title":100,"gallerySection_title":100,"gallerySection_intro":1000,"contact_title":100,"contact_intro":1000,"service_1_title":100,"service_1_description":1000,"service_2_title":100,"service_2_description":1000,"service_3_title":100,"service_3_description":1000,"service_4_title":100,"service_4_description":1000,"service_5_title":100,"service_5_description":1000,"service_6_title":100,"service_6_description":1000,"story_1":1800,"story_2":1800,"story_3":1800,"story_4":1800,"experience_1_title":150,"experience_2_title":150,"experience_3_title":150,"experience_4_title":150,"experience_5_title":150,"experience_6_title":150,"experience_1_description":700,"experience_2_description":700,"experience_3_description":700,"experience_4_description":700,"experience_5_description":700,"experience_6_description":700,"topic_1":50,"topic_2":50,"topic_3":50,"topic_4":50,"topic_5":50,"topic_6":50,"topic_7":50,"topic_8":50,"topic_9":50,"gallery_1_caption":200,"gallery_2_caption":200,"gallery_3_caption":200,"gallery_4_caption":200,"education_heading":100,"work_heading":100,"contact_hint":400,"profile_photo":500,"gallery_1_photo":500,"gallery_2_photo":500,"gallery_3_photo":500,"gallery_4_photo":500}'::jsonb;
begin
 if not public.site_media_is_admin() then raise exception 'Forbidden' using errcode='42501'; end if;
 if p_manifest is null or jsonb_typeof(p_manifest)<>'object' then raise exception 'Invalid manifest'; end if;
 for k,val in select key,value from jsonb_each(p_manifest) loop
  lim := (limits->>k)::integer;
  if lim is null or jsonb_typeof(val)<>'string' or length(btrim(val#>>'{}'))=0 or length(val#>>'{}')>lim then raise exception 'Invalid text field: %',k; end if;
  if k in ('profile_photo','gallery_1_photo','gallery_2_photo','gallery_3_photo','gallery_4_photo') and (val#>>'{}') !~* '^images/([A-Za-z0-9_-][A-Za-z0-9_.-]*/)*[A-Za-z0-9_-][A-Za-z0-9_.-]*[.](jpg|jpeg|png|webp|avif|gif)$' then raise exception 'Invalid photo path: %',k; end if;
 end loop;
 update public.about_content_draft set manifest=p_manifest,revision=revision+1 where singleton and revision=p_revision returning revision into rev;
 if not found then raise exception 'Draft changed; reload'; end if;
 return rev;
end;
$$;
create function public.about_content_publish(p_revision bigint) returns bigint
language plpgsql security definer set search_path='' as $$
declare m jsonb; v bigint; rev bigint;
begin
 if not public.site_media_is_admin() then raise exception 'Forbidden' using errcode='42501'; end if;
 select manifest,revision into m,rev from public.about_content_draft where singleton for update;
 if not found or rev is distinct from p_revision then raise exception 'Draft changed; reload'; end if;
 insert into public.about_content_versions(manifest,published_by) values(m,auth.uid()) returning id into v;
 update public.about_content_live set version_id=v,manifest=m where singleton;
 update public.about_content_draft set revision=revision+1 where singleton;
 return v;
end;
$$;
create function public.about_content_restore(p_version bigint,p_revision bigint) returns bigint
language plpgsql security definer set search_path='' as $$
declare m jsonb; v bigint; rev bigint;
begin
 if not public.site_media_is_admin() then raise exception 'Forbidden' using errcode='42501'; end if;
 select revision into rev from public.about_content_draft where singleton for update;
 if not found or rev is distinct from p_revision then raise exception 'Draft changed; reload'; end if;
 select manifest into m from public.about_content_versions where id=p_version;
 if not found then raise exception 'Unknown version'; end if;
 insert into public.about_content_versions(manifest,published_by,restored_from) values(m,auth.uid(),p_version) returning id into v;
 update public.about_content_live set version_id=v,manifest=m where singleton;
 update public.about_content_draft set manifest=m,revision=revision+1 where singleton;
 return v;
end;
$$;
revoke all on function public.about_content_save(jsonb,bigint),public.about_content_publish(bigint),public.about_content_restore(bigint,bigint) from public,anon,authenticated;
grant execute on function public.about_content_save(jsonb,bigint),public.about_content_publish(bigint),public.about_content_restore(bigint,bigint) to authenticated;
commit;
