-- Adult activity category. Run once in Supabase SQL Editor.
-- Existing records, capacity, registration and age fields are untouched.
-- Handles a conventional CHECK allow-list on text/varchar or an enum.
-- Unknown constraints cause the entire transaction to roll back.
begin;
do $migration$
declare
  tbl text;
  rel regclass;
  colnum smallint;
  coltype oid;
  kind "char";
  type_schema text;
  type_name text;
  c record;
  expr text;
  normalized text;
  recognized integer;
  explicit_null boolean;
  labels text[];
begin
  foreach tbl in array array['events','routes'] loop
    rel := to_regclass('public.'||tbl);
    if rel is null then raise exception 'Missing public.%',tbl; end if;
    select a.attnum,a.atttypid,t.typtype,n.nspname,t.typname
      into colnum,coltype,kind,type_schema,type_name
      from pg_attribute a join pg_type t on t.oid=a.atttypid
      join pg_namespace n on n.oid=t.typnamespace
      where a.attrelid=rel and a.attname='event_type' and not a.attisdropped;
    if not found then raise exception 'Missing %.event_type',tbl; end if;
    if kind='e' then
      select array_agg(enumlabel::text order by enumsortorder) into labels from pg_enum where enumtypid=coltype;
      if not (labels @> array['family_day','night','special']::text[]) then
        raise exception 'Unexpected enum labels on %.event_type: %',tbl,labels;
      end if;
      execute format('alter type %I.%I add value if not exists %L',type_schema,type_name,'adult');
    elsif coltype not in ('text'::regtype,'character varying'::regtype) then
      raise exception 'Unsupported event_type data type on %: %',tbl,coltype::regtype;
    end if;
    recognized:=0;
    for c in select conname,conkey,conbin,convalidated from pg_constraint
      where conrelid=rel and contype='c' and colnum=any(conkey)
    loop
      if c.conkey<>array[colnum]::smallint[] then
        raise exception 'Inspect multi-column category constraint %.%',tbl,c.conname;
      end if;
      expr:=pg_get_expr(c.conbin,rel);
      -- Only rewrite an ordinary category allow-list; refuse unrelated rules.
      normalized:=regexp_replace(expr,'::(text|character varying)(\[\])?','','g');
      normalized:=regexp_replace(normalized,'[[:space:]()]','','g');
      -- The events table explicitly permits NULL before its category allow-list.
      explicit_null := left(normalized,length('event_typeISNULLOR'))='event_typeISNULLOR';
      if explicit_null then
        normalized := substr(normalized,length('event_typeISNULLOR')+1);
      end if;
      if normalized !~ '^event_type=ANYARRAY\[''(family_day|night|special|adult)''(,''(family_day|night|special|adult)'')*\]$'
         or position('family_day' in normalized)=0 or position('night' in normalized)=0 or position('special' in normalized)=0 then
        raise exception 'Inspect unfamiliar category constraint %.%: %',tbl,c.conname,expr;
      end if;
      recognized:=recognized+1;
      if position('''adult''' in normalized)=0 then
        execute format('alter table %s drop constraint %I',rel,c.conname);
        execute format('alter table %s add constraint %I check (%sevent_type::text in (%L,%L,%L,%L))%s',rel,c.conname,case when explicit_null then 'event_type IS NULL OR ' else '' end,'family_day','night','special','adult',case when c.convalidated then '' else ' not valid' end);
      end if;
    end loop;
    raise notice '%: % category check(s) inspected; type %',tbl,recognized,coltype::regtype;
  end loop;
end;
$migration$;
commit;
-- Confirm category definitions after migration.
select t.relname as table_name,c.conname,pg_get_constraintdef(c.oid) as definition
from pg_constraint c join pg_class t on t.oid=c.conrelid
join pg_namespace n on n.oid=t.relnamespace
where n.nspname='public' and t.relname in ('events','routes') and c.contype='c'
order by t.relname,c.conname;
