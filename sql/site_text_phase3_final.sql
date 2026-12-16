-- Phase 3.0 final: extend existing save RPC. Requires phase1; includes phase2 keys.
begin;
create or replace function public.site_text_save(p_manifest jsonb,p_revision bigint) returns bigint
language plpgsql security definer set search_path='' as $$
declare k text; val jsonb; lim integer; rev bigint;
limits constant jsonb := '{"hero_title":100,"hero_description":500,"journal_title":100,"journal_description":500,"wildlife_title":100,"forest_title":100,"forest_description":500,"service_title":100,"service_description":500,"family_title":100,"family_description":500,"night_title":100,"night_description":500,"education_title":100,"education_description":500,"routes_title":100,"about_title":100,"about_description":500,"cta_title":100,"cta_description":500,"partners_title":100,"wildlife_01_name":60,"wildlife_01_description":300,"wildlife_02_name":60,"wildlife_02_description":300,"wildlife_03_name":60,"wildlife_03_description":300,"wildlife_04_name":60,"wildlife_04_description":300,"wildlife_05_name":60,"wildlife_05_description":300,"wildlife_06_name":60,"wildlife_06_description":300,"wildlife_07_name":60,"wildlife_07_description":300,"wildlife_08_name":60,"wildlife_08_description":300,"wildlife_09_name":60,"wildlife_09_description":300,"wildlife_10_name":60,"wildlife_10_description":300,"wildlife_11_name":60,"wildlife_11_description":300,"forest_day_title":100,"forest_day_description":500,"forest_night_title":100,"forest_night_description":500,"forest_hint_title":100,"forest_hint_description":300,"forest_complete":100,"forest_reset_label":60,"forest_day_label":60,"forest_night_label":60,"forest_fact_thrush":700,"forest_fact_marten":700,"forest_fact_squirrel":700,"forest_fact_snake":700,"hero_cta_label":80,"hero_cta_url":500,"journal_cta_label":80,"journal_cta_url":500,"forest_cta_label":80,"forest_cta_url":500,"about_cta_label":80,"about_cta_url":500,"calendar_cta_label":80,"calendar_cta_url":500,"contact_cta_label":80,"contact_cta_url":500,"partners_cta_label":80,"partners_cta_url":500,"nav_home_label":40,"nav_home_url":500,"nav_explore_label":40,"nav_explore_url":500,"nav_calendar_label":40,"nav_calendar_url":500,"nav_about_label":40,"nav_about_url":500,"family_url":500,"night_url":500,"education_url":500,"seo_title":120,"seo_description":300,"seo_social_title":120,"seo_social_description":300,"seo_social_image":500}'::jsonb;
begin
 if not public.site_media_is_admin() then raise exception 'Forbidden' using errcode='42501'; end if;
 if p_manifest is null or jsonb_typeof(p_manifest)<>'object' then raise exception 'Invalid manifest'; end if;
 for k,val in select key,value from jsonb_each(p_manifest) loop
  lim := (limits->>k)::integer;
  if lim is null or jsonb_typeof(val)<>'string' or length(btrim(val#>>'{}'))=0 or length(val#>>'{}')>lim then raise exception 'Invalid text field: %',k; end if;
  if k in ('hero_cta_url','journal_cta_url','forest_cta_url','about_cta_url','calendar_cta_url','contact_cta_url','partners_cta_url','nav_home_url','nav_explore_url','nav_calendar_url','nav_about_url','family_url','night_url','education_url','seo_social_image') then
   if (val#>>'{}') ~ '[[:space:][:cntrl:]<>"''\\]' or not (
    (val#>>'{}') ~ '^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?([/?#]|$)'
    or (k<>'seo_social_image' and (val#>>'{}') in ('#top','#journal','#habitat'))
    or (k='contact_cta_url' and (val#>>'{}') ~ '^mailto:[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}
 update public.site_text_draft set manifest=p_manifest,revision=revision+1 where singleton and revision=p_revision returning revision into rev;
 if not found then raise exception 'Draft changed; reload'; end if;
 return rev;
end $$;
revoke all on function public.site_text_save(jsonb,bigint) from public,anon,authenticated;
grant execute on function public.site_text_save(jsonb,bigint) to authenticated;
commit;
)
   ) then raise exception 'Invalid URL field: %',k; end if;
  end if;
 end loop;
 update public.site_text_draft set manifest=p_manifest,revision=revision+1 where singleton and revision=p_revision returning revision into rev;
 if not found then raise exception 'Draft changed; reload'; end if;
 return rev;
end $$;
revoke all on function public.site_text_save(jsonb,bigint) from public,anon,authenticated;
grant execute on function public.site_text_save(jsonb,bigint) to authenticated;
commit;
