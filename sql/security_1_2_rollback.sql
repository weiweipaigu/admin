begin;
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

    if v_name is null then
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
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_result jsonb;
begin
  if p_public_reference is null
     or nullif(btrim(coalesce(p_email, '')), '') is null then
    return null;
  end if;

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
drop table security_internal.lookup_limits;
commit;
