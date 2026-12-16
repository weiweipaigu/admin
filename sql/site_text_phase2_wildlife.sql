-- Phase 3.0.2: extend existing text validation only. Requires phase1.
begin;
create or replace function public.site_text_save(p_manifest jsonb,p_revision bigint) returns bigint
language plpgsql security definer set search_path='' as $$
declare k text; val jsonb; lim integer; rev bigint;
limits constant jsonb := '{"hero_title":100,"hero_description":500,"journal_title":100,"journal_description":500,"wildlife_title":100,"forest_title":100,"forest_description":500,"service_title":100,"service_description":500,"family_title":100,"family_description":500,"night_title":100,"night_description":500,"education_title":100,"education_description":500,"routes_title":100,"about_title":100,"about_description":500,"cta_title":100,"cta_description":500,"partners_title":100,"wildlife_01_name":60,"wildlife_01_description":300,"wildlife_02_name":60,"wildlife_02_description":300,"wildlife_03_name":60,"wildlife_03_description":300,"wildlife_04_name":60,"wildlife_04_description":300,"wildlife_05_name":60,"wildlife_05_description":300,"wildlife_06_name":60,"wildlife_06_description":300,"wildlife_07_name":60,"wildlife_07_description":300,"wildlife_08_name":60,"wildlife_08_description":300,"wildlife_09_name":60,"wildlife_09_description":300,"wildlife_10_name":60,"wildlife_10_description":300,"wildlife_11_name":60,"wildlife_11_description":300}'::jsonb;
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
revoke all on function public.site_text_save(jsonb,bigint) from public,anon,authenticated;
grant execute on function public.site_text_save(jsonb,bigint) to authenticated;
commit;
