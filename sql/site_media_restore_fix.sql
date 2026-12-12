begin;
create or replace function public.site_media_restore(p_version bigint) returns bigint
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
commit;
