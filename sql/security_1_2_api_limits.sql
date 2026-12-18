-- Security 1.2: bounded per-order lookup and per-email/event successful submission limits.
begin;
create schema if not exists security_internal;
revoke all on schema security_internal from public,anon,authenticated;
create table security_internal.lookup_limits (
 registration_id bigint primary key references public.registrations(id) on delete cascade,
 window_start timestamptz not null,
 attempts integer not null check(attempts between 1 and 31)
);
alter table security_internal.lookup_limits enable row level security;
revoke all on security_internal.lookup_limits from public,anon,authenticated;
CREATE OR REPLACE FUNCTION public.submit_registration_v3(p_event_id bigint, p_contact_name text, p_phone text, p_email text, p_line_id text, p_participants jsonb, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_event public.events%rowtype;
  v_registered integer := 0;
  v_quantity integer := 0;
  v_registration_id bigint;
  v_public_reference uuid;
  v_registration_status text;
  v_payment_due_at timestamptz;
  v_waitlist_position integer;
  v_participant jsonb;
  v_name text;
  v_birthday date;
  v_clean_note text;
begin
  if p_event_id is null then
    raise exception '活動編號不可為空';
  end if;

  if nullif(btrim(p_contact_name), '') is null then
    raise exception '請填寫聯絡人姓名';
  end if;

  if nullif(btrim(p_phone), '') is null then
    raise exception '請填寫聯絡電話';
  end if;

  if nullif(btrim(p_email), '') is null then
    raise exception '請填寫 E-mail';
  end if;

  if p_participants is null or jsonb_typeof(p_participants) <> 'array' then
    raise exception '參加者資料格式錯誤';
  end if;

  if char_length(btrim(p_contact_name)) > 80 or char_length(btrim(p_phone)) > 40
     or char_length(btrim(p_email)) > 160 or char_length(btrim(coalesce(p_line_id,''))) > 100
     or btrim(p_email) !~ '^[^[:space:]@]+@[^[:space:]@]+$'
     or pg_column_size(p_participants) > 65536 then
    raise exception '報名資料格式或長度不符';
  end if;
  v_quantity := jsonb_array_length(p_participants);

  if v_quantity < 1 then
    raise exception '至少需要 1 位參加者';
  end if;

  if v_quantity > 20 then
    raise exception '單次報名最多 20 位參加者';
  end if;

  v_clean_note := nullif(btrim(coalesce(p_note, '')), '');

  if v_clean_note is not null and char_length(v_clean_note) > 1000 then
    raise exception '備註最多 1000 字';
  end if;

  -- 鎖定活動，避免多人同時送出造成超額。
  select *
  into v_event
  from public.events
  where id = p_event_id
  for update;

  if not found then
    raise exception '找不到此活動';
  end if;

  if v_event.status <> 'open' then
    raise exception '此活動目前未開放報名';
  end if;

  -- Event row is locked above; concurrent registrations for the same event serialize.
  if (select count(*) from public.registrations r
      where r.event_id=p_event_id and lower(btrim(r.email))=lower(btrim(p_email))
      and r.created_at >= now()-interval '10 minutes') >= 5 then
    raise exception '短時間內已多次報名此活動，請稍後再試或聯絡管理員。';
  end if;

  select coalesce(sum(r.quantity), 0)::integer
  into v_registered
  from public.registrations r
  where r.event_id = p_event_id
    and r.status in ('confirmed','pending');

  if v_registered + v_quantity <= v_event.capacity then
    v_registration_status := 'pending';
    v_payment_due_at := now() + interval '5 days';
  else
    v_registration_status := 'waitlisted';
    v_payment_due_at := null;
  end if;

  insert into public.registrations (
    event_id,
    name,
    phone,
    email,
    line_id,
    quantity,
    status,
    payment_status,
    payment_due_at,
    note
  )
  values (
    p_event_id,
    btrim(p_contact_name),
    btrim(p_phone),
    lower(btrim(p_email)),
    nullif(btrim(coalesce(p_line_id, '')), ''),
    v_quantity,
    v_registration_status,
    'unpaid',
    v_payment_due_at,
    v_clean_note
  )
  returning id, public_reference
  into v_registration_id, v_public_reference;

  for v_participant in
    select value
    from jsonb_array_elements(p_participants)
  loop
    v_name := nullif(btrim(v_participant ->> 'name'), '');

    if jsonb_typeof(v_participant) <> 'object' or v_name is null or char_length(v_name)>80 then
      raise exception '每位參加者都必須填寫姓名';
    end if;

    if nullif(v_participant ->> 'birthday', '') is null then
      v_birthday := null;
    else
      begin
        v_birthday := (v_participant ->> 'birthday')::date;
      exception
        when others then
          raise exception '參加者生日格式錯誤';
      end;
    end if;

    insert into public.participants (
      registration_id,
      name,
      birthday
    )
    values (
      v_registration_id,
      v_name,
      v_birthday
    );
  end loop;

  if v_registration_status = 'waitlisted' then
    select count(*)::integer
    into v_waitlist_position
    from public.registrations r
    where r.event_id = p_event_id
      and r.status = 'waitlisted'
      and r.id <= v_registration_id;
  end if;

  return jsonb_build_object(
    'public_reference', v_public_reference,
    'status', v_registration_status,
    'payment_due_at', v_payment_due_at,
    'waitlist_position', v_waitlist_position
  );
end;
$function$;
CREATE OR REPLACE FUNCTION public.lookup_registration(p_public_reference uuid, p_email text)
 RETURNS jsonb
 LANGUAGE plpgsql
 VOLATILE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_result jsonb;
  v_registration_id bigint;
  v_attempts integer;
begin
  if p_public_reference is null
     or nullif(btrim(coalesce(p_email, '')), '') is null then
    return null;
  end if;

  if char_length(btrim(p_email)) > 160 then return null; end if;
  -- Only allocate a bounded counter for an existing registration, not arbitrary UUIDs.
  select r.id into v_registration_id from public.registrations r
    where r.public_reference=p_public_reference;
  if not found then return null; end if;
  insert into security_internal.lookup_limits as l(registration_id,window_start,attempts)
    values(v_registration_id,now(),1)
    on conflict(registration_id) do update set
      attempts=case when l.window_start <= now()-interval '10 minutes' then 1 else least(l.attempts+1,31) end,
      window_start=case when l.window_start <= now()-interval '10 minutes' then now() else l.window_start end
    returning attempts into v_attempts;
  if v_attempts>30 then return null; end if;

  select jsonb_build_object(
    'public_reference', r.public_reference,
    'status', r.status,
    'payment_due_at', r.payment_due_at,
    'waitlist_position',
      case
        when r.status = 'waitlisted' then (
          select count(*)::integer
          from public.registrations w
          where w.event_id = r.event_id
            and w.status = 'waitlisted'
            and w.id <= r.id
        )
        else null
      end,
    'contact_name', r.name,
    'quantity', r.quantity,
    'note', r.note,
    'created_at', r.created_at,

    'event', jsonb_build_object(
      'title', e.title,
      'event_date', e.event_date,
      'start_time', e.start_time,
      'end_time', e.end_time,
      'location', e.location
    ),

    'participants',
      coalesce(
        (
          select jsonb_agg(
            jsonb_build_object('name', p.name)
            order by p.id
          )
          from public.participants p
          where p.registration_id = r.id
        ),
        '[]'::jsonb
      )
  )
  into v_result
  from public.registrations r
  join public.events e
    on e.id = r.event_id
  where r.public_reference = p_public_reference
    and lower(r.email) = lower(btrim(p_email))
  limit 1;

  return v_result;
end;
$function$;
commit;
