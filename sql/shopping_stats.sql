-- Shopping counters only; requires existing site_media_is_admin().
-- Run once in SQL Editor; safe to repeat. No image or booking table changes.
begin;
create table if not exists public.shop_campaigns (
 product_id text primary key check(product_id ~ '^[A-Za-z0-9_-]{1,100}$'),
 title text not null check(length(title) between 1 and 200)
);
create table if not exists public.shop_daily_counts (
 day date not null,
 product_id text not null references public.shop_campaigns(product_id),
 event text not null check(event in ('landing','shop_click')),
 source text not null check(source in ('home','other')),
 hits bigint not null default 0 check(hits between 0 and 1000000),
 primary key(day,product_id,event,source)
);
alter table public.shop_campaigns enable row level security;
alter table public.shop_daily_counts enable row level security;
revoke all on public.shop_campaigns,public.shop_daily_counts from public,anon,authenticated;
insert into public.shop_campaigns(product_id,title) values
('snow-factory-2026-10','SNOW FACTORY 雪坊精品優格'),
('item-mxqf9v53-d04mf','《多山小地瓜》綠蠵龜娃娃'),
('item-mxqg1kt8-cvc59','ALL CLEAN 酵素清潔全系列'),
('item-mthcb0wo-ty477','《How It Works 知識大圖解》科普雜誌'),
('item-msptuq1e-wog46','可可寶拉：怪奇科學研究所 1 死掉的鯨魚為什麼會爆炸？')
on conflict(product_id) do nothing;

create or replace function public.shop_record_event(p_product text,p_event text,p_source text)
returns void language plpgsql security definer set search_path='' as $body$
begin
 if p_product is null or p_event is null or p_source is null
    or p_product !~ '^[A-Za-z0-9_-]{1,100}$'
    or p_event not in ('landing','shop_click') or p_source not in ('home','other') then
  return;
 end if;
 if not exists(select 1 from public.shop_campaigns c where c.product_id=p_product) then return; end if;
 insert into public.shop_daily_counts as d(day,product_id,event,source,hits)
 values((now() at time zone 'Asia/Taipei')::date,p_product,p_event,p_source,1)
 on conflict(day,product_id,event,source) do update set hits=d.hits+1 where d.hits<1000000;
end;
$body$;

create or replace function public.shop_stats_register(p_items jsonb)
returns integer language plpgsql security definer set search_path='' as $body$
declare item jsonb; pid text; name text; n integer:=0;
begin
 if not public.site_media_is_admin() then raise exception 'Forbidden' using errcode='42501'; end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' then raise exception 'Invalid products'; end if;
 if jsonb_array_length(p_items)>500 then raise exception 'Too many products'; end if;
 for item in select value from jsonb_array_elements(p_items) loop
  if jsonb_typeof(item)<>'object' then raise exception 'Invalid product'; end if;
  pid:=item->>'id';name:=item->>'title';
  if pid is null or pid !~ '^[A-Za-z0-9_-]{1,100}$' or name is null or length(btrim(name)) not between 1 and 200 then raise exception 'Invalid product ID or title'; end if;
  insert into public.shop_campaigns(product_id,title) values(pid,name)
  on conflict(product_id) do update set title=excluded.title;
  n:=n+1;
 end loop;
 return n;
end;
$body$;

create or replace function public.shop_stats_read(p_days integer)
returns table(product_id text,title text,home_landings bigint,other_landings bigint,home_clicks bigint,other_clicks bigint)
language plpgsql stable security definer set search_path='' as $body$
begin
 if not public.site_media_is_admin() then raise exception 'Forbidden' using errcode='42501'; end if;
 if p_days is null or p_days not in (7,30,90) then raise exception 'Invalid range'; end if;
 return query
 select c.product_id,c.title,
  coalesce(sum(d.hits) filter(where d.event='landing' and d.source='home'),0)::bigint,
  coalesce(sum(d.hits) filter(where d.event='landing' and d.source='other'),0)::bigint,
  coalesce(sum(d.hits) filter(where d.event='shop_click' and d.source='home'),0)::bigint,
  coalesce(sum(d.hits) filter(where d.event='shop_click' and d.source='other'),0)::bigint
 from public.shop_campaigns c left join public.shop_daily_counts d
 on d.product_id=c.product_id and d.day between (now() at time zone 'Asia/Taipei')::date-(p_days-1) and (now() at time zone 'Asia/Taipei')::date
 group by c.product_id,c.title order by c.title,c.product_id;
end;
$body$;
revoke all on function public.shop_record_event(text,text,text),public.shop_stats_register(jsonb),public.shop_stats_read(integer) from public,anon,authenticated;
grant execute on function public.shop_record_event(text,text,text) to anon,authenticated;
grant execute on function public.shop_stats_register(jsonb),public.shop_stats_read(integer) to authenticated;
commit;
