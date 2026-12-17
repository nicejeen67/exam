-- Supabase SQL Editor에서 기존 AI EXAM DB에 한 번 실행하세요.
begin;
alter table ax.users add column if not exists temp_password_until timestamptz;

create or replace function public.ax_admin_temp_password(p_token text, p_user_id bigint, p_username text)
returns jsonb language plpgsql security definer set search_path = pg_catalog, ax, extensions, pg_temp as $$
declare
  secret text;
begin
  perform ax.require_admin(p_token);
  secret := translate(encode(gen_random_bytes(15), 'base64'), '+/', '-_');
  update ax.users
     set password_hash = crypt(secret, gen_salt('bf', 10)),
         temp_password_until = clock_timestamp() + interval '24 hours',
         failed_logins = 0, locked_until = null
   where id = p_user_id and username = p_username
     and role in ('student','professor') and status = 'active';
  if not found then perform ax.fail('활성 상태인 학생 또는 교수 계정만 발급할 수 있습니다.'); end if;
  delete from ax.sessions where user_id = p_user_id;
  return jsonb_build_object('temporary_password', secret);
end $$;

create or replace function public.ax_login(p_username text, p_password text) returns jsonb
language plpgsql security definer set search_path = ax, extensions, public as $$
declare u ax.users;
        t text := encode(gen_random_bytes(32), 'hex');
begin
  select * into u from ax.users where lower(username) = lower(btrim(coalesce(p_username, ''))) for update;
  if not found then
    perform crypt('timing-dummy', gen_salt('bf', 10));
    return jsonb_build_object('error', '아이디 또는 비밀번호가 올바르지 않습니다.');
  end if;
  if u.locked_until is not null and u.locked_until > now() then
    return jsonb_build_object('error', format('로그인 실패가 반복되어 잠시 잠겼습니다. %s분 후 다시 시도해 주세요.',
      greatest(1, ceil(extract(epoch from (u.locked_until - now())) / 60)::int)));
  end if;
  if crypt(coalesce(p_password, ''), u.password_hash) <> u.password_hash then
    update ax.users
       set failed_logins = case when failed_logins + 1 >= 5 then 0 else failed_logins + 1 end,
           locked_until  = case when failed_logins + 1 >= 5 then now() + interval '10 minutes' else locked_until end
     where id = u.id;
    return jsonb_build_object('error', '아이디 또는 비밀번호가 올바르지 않습니다.');
  end if;
  if u.status = 'pending' then return jsonb_build_object('error', '관리자 승인 대기 중인 계정입니다. 승인 후 로그인할 수 있습니다.'); end if;
  if u.status = 'rejected' then return jsonb_build_object('error', '가입이 거부된 계정입니다. 관리자에게 문의해 주세요.'); end if;

  if u.temp_password_until is not null then
    if u.temp_password_until <= clock_timestamp() then
      return jsonb_build_object('error', '임시 비밀번호가 만료되었습니다. 관리자에게 재발급을 요청하세요.');
    end if;
    return jsonb_build_object('password_change_required', true);
  end if;

  update ax.users set failed_logins = 0, locked_until = null where id = u.id;
  delete from ax.sessions where expires_at < now();
  insert into ax.sessions(token_hash, user_id, expires_at)
  values (encode(digest(t, 'sha256'), 'hex'), u.id, now() + interval '14 days');
  return jsonb_build_object('token', t, 'user', ax.user_json(u));
end $$;

create or replace function public.ax_change_password(p_token text, p_current text, p_new text) returns jsonb
language plpgsql security definer set search_path = ax, extensions, public as $$
declare me ax.users := ax.auth(p_token);
begin
  if crypt(coalesce(p_current, ''), me.password_hash) <> me.password_hash then perform ax.fail('현재 비밀번호가 일치하지 않습니다.'); end if;
  if char_length(coalesce(p_new, '')) < 8 or char_length(p_new) > 64 then perform ax.fail('새 비밀번호는 8자 이상 64자 이하로 입력해 주세요.'); end if;
  update ax.users set password_hash = crypt(p_new, gen_salt('bf', 10)) where id = me.id and password_hash = me.password_hash and temp_password_until is null;
  if not found then perform ax.fail('다시 로그인해 주세요.'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- 로그인 검증과 실패 횟수 제한을 공유하고, 새 비밀번호 설정 전에는 세션을 발급하지 않습니다.
create or replace function public.ax_finish_temp_password(p_username text, p_password text, p_new text)
returns jsonb language plpgsql security definer set search_path = pg_catalog, ax, extensions, pg_temp as $$
declare
  u ax.users;
  result jsonb;
begin
  select * into u from ax.users where lower(username) = lower(btrim(p_username)) for update;
  if not found or u.temp_password_until is null or u.status <> 'active'
     or u.role not in ('student','professor') then
    perform ax.fail('임시 비밀번호를 다시 확인하고 로그인해 주세요.');
  end if;
  result := public.ax_login(p_username, p_password);
  if result->>'password_change_required' is distinct from 'true' then return result; end if;
  if char_length(coalesce(p_new,'')) not between 8 and 64 or octet_length(p_new) > 72
     or btrim(p_new) = '' or p_new = p_password then
    perform ax.fail('임시 비밀번호와 다른 새 비밀번호를 입력하세요. (8~64자, 최대 72바이트)');
  end if;
  update ax.users set password_hash = crypt(p_new, gen_salt('bf', 10)),
    temp_password_until = null, failed_logins = 0, locked_until = null where id = u.id;
  return public.ax_login(p_username, p_new);
end $$;

revoke all on function public.ax_admin_temp_password(text,bigint,text), public.ax_finish_temp_password(text,text,text) from public;
grant execute on function public.ax_admin_temp_password(text,bigint,text), public.ax_finish_temp_password(text,text,text) to anon, authenticated;
-- 전화번호는 관리자 명단과 본인의 연락처 화면에서만 조회합니다.
alter table ax.users add column if not exists phone text;

create or replace function ax.clean_phone(v text) returns text
language plpgsql immutable set search_path = pg_catalog as $$
declare digits text := nullif(translate(btrim(v), ' -()', ''), '');
begin
  if digits is not null and digits !~ '^(0[0-9]{8,10}|[+][1-9][0-9]{7,14})$' then
    raise exception '전화번호를 확인하세요. 예) 010-1234-5678';
  end if;
  return digits;
end $$;
revoke all on function ax.clean_phone(text) from public;

create or replace function public.ax_register_with_phone(p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ax, pg_temp as $$
declare
  phone_value text := ax.clean_phone(p->>'phone');
  result jsonb;
begin
  if phone_value is null then raise exception '전화번호를 입력해 주세요.'; end if;
  result := public.ax_register(p - 'phone');
  if result ? 'error' then return result; end if;
  update ax.users set phone = phone_value where username = btrim(p->>'username');
  if not found then raise exception '전화번호를 저장하지 못했습니다. 가입 정보를 확인해 주세요.'; end if;
  return result;
end $$;
-- 가입은 전화번호를 검증하는 함수에서만 허용합니다.
revoke execute on function public.ax_register(jsonb) from public, anon, authenticated;

create or replace function public.ax_my_phone(p_token text, p_phone text default null) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ax, pg_temp as $$
declare me ax.users := ax.auth(p_token);
begin
  if p_phone is not null then
    me.phone := ax.clean_phone(p_phone);
    update ax.users set phone = me.phone where id = me.id;
  end if;
  return jsonb_build_object('phone', me.phone);
end $$;

create or replace function public.ax_admin_users(p_token text, p_kind text) returns jsonb
language plpgsql security definer set search_path = ax, extensions, public as $$
declare me ax.users := ax.require_admin(p_token);
begin
  return (select coalesce(jsonb_agg(ax.user_json(u) || jsonb_build_object(
            'phone', u.phone, 'file_count', (select count(*) from ax.student_files f where f.owner_id = u.id)) order by u.created_at desc), '[]'::jsonb)
            from ax.users u
           where (p_kind = 'pending-professors' and u.role = 'professor' and u.status = 'pending')
              or (p_kind = 'professors' and u.role = 'professor')
              or (p_kind = 'students' and u.role = 'student')
              or (p_kind = 'admins' and u.role = 'admin'));
end $$;

revoke all on function public.ax_my_phone(text,text), public.ax_register_with_phone(jsonb) from public;
grant execute on function public.ax_my_phone(text,text), public.ax_register_with_phone(jsonb) to anon, authenticated;
notify pgrst, 'reload schema';
commit;
