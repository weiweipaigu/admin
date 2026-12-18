-- Emergency rollback only: restores legacy email authorization.
begin;
CREATE OR REPLACE FUNCTION public.admin_archive_event(p_event_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if lower(coalesce(auth.jwt()->>'email','')) <> lower('wesker.hung@outlook.com') then
    raise exception '沒有管理員權限';
  end if;
  update public.events set status='archived' where id=p_event_id;
  if not found then raise exception '找不到這個活動'; end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_cancel_registration(p_registration_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if lower(coalesce(auth.jwt() ->> 'email', '')) <> lower('wesker.hung@outlook.com') then
    raise exception '沒有管理員權限';
  end if;

  update public.registrations
  set status = 'cancelled'
  where id = p_registration_id;

  if not found then
    raise exception '找不到這筆報名';
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_delete_event(p_event_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_registration_count integer;
begin
  if lower(coalesce(auth.jwt()->>'email','')) <> lower('wesker.hung@outlook.com') then
    raise exception '沒有管理員權限';
  end if;

  if not exists(select 1 from public.events where id=p_event_id) then
    raise exception '找不到這個活動';
  end if;

  select count(*)::integer into v_registration_count
  from public.registrations where event_id=p_event_id;

  if v_registration_count > 0 then
    raise exception '此活動已有 % 筆報名資料，請改用封存活動', v_registration_count;
  end if;

  delete from public.events where id=p_event_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_delete_registration(p_registration_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if lower(coalesce(auth.jwt() ->> 'email', '')) <> lower('wesker.hung@outlook.com') then
    raise exception '沒有管理員權限';
  end if;

  delete from public.registrations
  where id = p_registration_id;

  if not found then
    raise exception '找不到這筆報名';
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_promote_waitlist(p_registration_id bigint)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_event_id bigint;
  v_quantity integer;
  v_status text;
  v_capacity integer;
  v_registered integer;
  v_due timestamptz;
begin
  if lower(coalesce(auth.jwt() ->> 'email', '')) <> lower('wesker.hung@outlook.com') then
    raise exception '沒有管理員權限';
  end if;

  select r.event_id, r.quantity, r.status
  into v_event_id, v_quantity, v_status
  from public.registrations r
  where r.id = p_registration_id
  for update;

  if not found then
    raise exception '找不到這筆報名';
  end if;

  if v_status <> 'waitlisted' then
    raise exception '只有備取中的報名可以轉為正取';
  end if;

  select e.capacity
  into v_capacity
  from public.events e
  where e.id = v_event_id
  for update;

  if not found then
    raise exception '找不到活動';
  end if;

  select coalesce(sum(r.quantity), 0)::integer
  into v_registered
  from public.registrations r
  where r.event_id = v_event_id
    and r.id <> p_registration_id
    and r.status in ('confirmed','pending');

  if v_registered + v_quantity > v_capacity then
    raise exception '目前名額不足。此組需要 % 名，目前只剩 % 名',
      v_quantity,
      greatest(v_capacity - v_registered, 0);
  end if;

  v_due := now() + interval '5 days';

  update public.registrations
  set
    status = 'pending',
    payment_status = 'unpaid',
    payment_due_at = v_due,
    promoted_at = now()
  where id = p_registration_id;

  return v_due;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_restore_registration(p_registration_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_event_id bigint;
  v_quantity integer;
  v_status text;
  v_payment_status text;
  v_capacity integer;
  v_registered integer;
begin
  if lower(coalesce(auth.jwt() ->> 'email', '')) <> lower('wesker.hung@outlook.com') then
    raise exception '沒有管理員權限';
  end if;

  select r.event_id, r.quantity, r.status, r.payment_status
  into v_event_id, v_quantity, v_status, v_payment_status
  from public.registrations r
  where r.id = p_registration_id
  for update;

  if not found then
    raise exception '找不到這筆報名';
  end if;

  if v_status <> 'cancelled' then
    raise exception '只有已取消的報名可以恢復';
  end if;

  select e.capacity
  into v_capacity
  from public.events e
  where e.id = v_event_id
  for update;

  if not found then
    raise exception '找不到活動';
  end if;

  select coalesce(sum(r.quantity), 0)::integer
  into v_registered
  from public.registrations r
  where r.event_id = v_event_id
    and r.id <> p_registration_id
    and r.status in ('confirmed','pending');

  if v_registered + v_quantity > v_capacity then
    raise exception '目前剩餘名額不足，無法恢復此報名';
  end if;

  if v_payment_status = 'paid' then
    update public.registrations
    set
      status = 'confirmed',
      payment_due_at = null
    where id = p_registration_id;
  else
    update public.registrations
    set
      status = 'pending',
      payment_status = 'unpaid',
      payment_due_at = now() + interval '5 days'
    where id = p_registration_id;
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_unarchive_event(p_event_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if lower(coalesce(auth.jwt()->>'email','')) <> lower('wesker.hung@outlook.com') then
    raise exception '沒有管理員權限';
  end if;
  update public.events set status='open' where id=p_event_id and status='archived';
  if not found then raise exception '找不到已封存的活動'; end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_update_payment_status(p_registration_id bigint, p_payment_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_status text;
begin
  if lower(coalesce(auth.jwt() ->> 'email', '')) <> lower('wesker.hung@outlook.com') then
    raise exception '沒有管理員權限';
  end if;

  if p_payment_status not in ('unpaid','paid','refunded') then
    raise exception '無效的繳費狀態';
  end if;

  select r.status
  into v_status
  from public.registrations r
  where r.id = p_registration_id
  for update;

  if not found then
    raise exception '找不到這筆報名';
  end if;

  if v_status = 'waitlisted' and p_payment_status = 'paid' then
    raise exception '這筆仍是備取，請先按「轉為正取（待付款）」';
  end if;

  update public.registrations
  set
    payment_status = p_payment_status,
    status = case
      when v_status = 'pending' and p_payment_status = 'paid'
        then 'confirmed'
      else status
    end
  where id = p_registration_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_update_registration(p_registration_id bigint, p_contact_name text, p_phone text, p_email text, p_line_id text, p_participants jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_admin_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
  v_event_id bigint;
  v_status text;
  v_capacity integer;
  v_other_registered integer;
  v_quantity integer;
  v_participant jsonb;
  v_name text;
  v_birthday date;
begin
  if v_admin_email <> lower('wesker.hung@outlook.com') then
    raise exception '沒有管理員權限';
  end if;

  if p_contact_name is null or btrim(p_contact_name) = '' then
    raise exception '請填寫聯絡人姓名';
  end if;
  if p_phone is null or btrim(p_phone) = '' then
    raise exception '請填寫聯絡電話';
  end if;
  if p_email is null or btrim(p_email) = '' then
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
    raise exception '單次報名人數過多';
  end if;

  -- 鎖定 registration
  select r.event_id, r.status
  into v_event_id, v_status
  from public.registrations r
  where r.id = p_registration_id
  for update;

  if not found then
    raise exception '找不到這筆報名';
  end if;

  -- 若仍是有效報名，修改人數時必須再次檢查容量
  if v_status in ('confirmed', 'pending') then
    select e.capacity
    into v_capacity
    from public.events e
    where e.id = v_event_id
    for update;

    select coalesce(sum(r.quantity), 0)::integer
    into v_other_registered
    from public.registrations r
    where r.event_id = v_event_id
      and r.id <> p_registration_id
      and r.status in ('confirmed', 'pending');

    if v_other_registered + v_quantity > v_capacity then
      raise exception '名額不足，目前最多只能將此報名調整為 % 人',
        greatest(v_capacity - v_other_registered, 0);
    end if;
  end if;

  update public.registrations
  set
    name = btrim(p_contact_name),
    phone = btrim(p_phone),
    email = lower(btrim(p_email)),
    line_id = nullif(btrim(p_line_id), ''),
    quantity = v_quantity
  where id = p_registration_id;

  delete from public.participants
  where registration_id = p_registration_id;

  for v_participant in
    select value from jsonb_array_elements(p_participants)
  loop
    v_name := btrim(coalesce(v_participant ->> 'name', ''));
    if v_name = '' then
      raise exception '每位參加者都必須填寫姓名';
    end if;

    begin
      v_birthday := nullif(v_participant ->> 'birthday', '')::date;
    exception when others then
      raise exception '參加者生日格式錯誤';
    end;

    insert into public.participants (registration_id, name, birthday)
    values (p_registration_id, v_name, v_birthday);
  end loop;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_update_registration_v2(p_registration_id bigint, p_contact_name text, p_phone text, p_email text, p_line_id text, p_participants jsonb, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_admin_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
  v_event_id bigint;
  v_status text;
  v_capacity integer;
  v_other_registered integer;
  v_quantity integer;
  v_participant jsonb;
  v_name text;
  v_birthday date;
  v_clean_note text;
begin
  if v_admin_email <> lower('wesker.hung@outlook.com') then
    raise exception '沒有管理員權限';
  end if;

  if p_contact_name is null or btrim(p_contact_name) = '' then
    raise exception '請填寫聯絡人姓名';
  end if;

  if p_phone is null or btrim(p_phone) = '' then
    raise exception '請填寫聯絡電話';
  end if;

  if p_email is null or btrim(p_email) = '' then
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
    raise exception '單次報名人數過多';
  end if;

  v_clean_note := nullif(btrim(coalesce(p_note, '')), '');

  if v_clean_note is not null and char_length(v_clean_note) > 1000 then
    raise exception '備註最多 1000 字';
  end if;

  -- 鎖定 registration
  select r.event_id, r.status
  into v_event_id, v_status
  from public.registrations r
  where r.id = p_registration_id
  for update;

  if not found then
    raise exception '找不到這筆報名';
  end if;

  -- 有效報名調整人數時重新檢查容量
  if v_status in ('confirmed', 'pending') then
    select e.capacity
    into v_capacity
    from public.events e
    where e.id = v_event_id
    for update;

    select coalesce(sum(r.quantity), 0)::integer
    into v_other_registered
    from public.registrations r
    where r.event_id = v_event_id
      and r.id <> p_registration_id
      and r.status in ('confirmed', 'pending');

    if v_other_registered + v_quantity > v_capacity then
      raise exception '名額不足，目前最多只能將此報名調整為 % 人',
        greatest(v_capacity - v_other_registered, 0);
    end if;
  end if;

  update public.registrations
  set
    name = btrim(p_contact_name),
    phone = btrim(p_phone),
    email = lower(btrim(p_email)),
    line_id = nullif(btrim(coalesce(p_line_id, '')), ''),
    quantity = v_quantity,
    note = v_clean_note
  where id = p_registration_id;

  delete from public.participants
  where registration_id = p_registration_id;

  for v_participant in
    select value
    from jsonb_array_elements(p_participants)
  loop
    v_name := btrim(coalesce(v_participant ->> 'name', ''));

    if v_name = '' then
      raise exception '每位參加者都必須填寫姓名';
    end if;

    begin
      v_birthday := nullif(v_participant ->> 'birthday', '')::date;
    exception
      when others then
        raise exception '參加者生日格式錯誤';
    end;

    insert into public.participants (
      registration_id,
      name,
      birthday
    )
    values (
      p_registration_id,
      v_name,
      v_birthday
    );
  end loop;
end;
$function$;
alter policy "Admin can read email logs" on "public"."email_logs" using ((lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = lower('wesker.hung@outlook.com'::text)));
alter policy "Admin can read email settings" on "public"."email_settings" using ((lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = lower('wesker.hung@outlook.com'::text)));
alter policy "Admin can update email settings" on "public"."email_settings" using ((lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = lower('wesker.hung@outlook.com'::text))) with check ((lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = lower('wesker.hung@outlook.com'::text)));
alter policy "Admin can insert events" on "public"."events" with check ((lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = lower('wesker.hung@outlook.com'::text)));
alter policy "Admin can read events" on "public"."events" using ((lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = lower('wesker.hung@outlook.com'::text)));
alter policy "Admin can update events" on "public"."events" using ((lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = lower('wesker.hung@outlook.com'::text))) with check ((lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = lower('wesker.hung@outlook.com'::text)));
alter policy "Admin can read participants" on "public"."participants" using ((lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = lower('wesker.hung@outlook.com'::text)));
alter policy "Admin can read registrations" on "public"."registrations" using ((lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = lower('wesker.hung@outlook.com'::text)));
alter policy "routes_admin_insert" on "public"."routes" with check ((lower(COALESCE((( SELECT auth.jwt() AS jwt) ->> 'email'::text), ''::text)) = 'wesker.hung@outlook.com'::text));
alter policy "routes_admin_read" on "public"."routes" using ((lower(COALESCE((( SELECT auth.jwt() AS jwt) ->> 'email'::text), ''::text)) = 'wesker.hung@outlook.com'::text));
alter policy "routes_admin_update" on "public"."routes" using ((lower(COALESCE((( SELECT auth.jwt() AS jwt) ->> 'email'::text), ''::text)) = 'wesker.hung@outlook.com'::text)) with check ((lower(COALESCE((( SELECT auth.jwt() AS jwt) ->> 'email'::text), ''::text)) = 'wesker.hung@outlook.com'::text));
alter policy "route_images_admin_delete" on "storage"."objects" using (((bucket_id = 'route-images'::text) AND (lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = 'wesker.hung@outlook.com'::text)));
alter policy "route_images_admin_insert" on "storage"."objects" with check (((bucket_id = 'route-images'::text) AND (lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = 'wesker.hung@outlook.com'::text)));
alter policy "route_images_admin_select" on "storage"."objects" using (((bucket_id = 'route-images'::text) AND (lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = 'wesker.hung@outlook.com'::text)));
alter policy "route_images_admin_update" on "storage"."objects" using (((bucket_id = 'route-images'::text) AND (lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = 'wesker.hung@outlook.com'::text))) with check (((bucket_id = 'route-images'::text) AND (lower(COALESCE((auth.jwt() ->> 'email'::text), ''::text)) = 'wesker.hung@outlook.com'::text)));
commit;
