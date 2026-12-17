-- Supabase SQL Editor에서 password-reset.sql 적용 후 실행하세요.
begin;
create or replace function public.ax_admin_edit_member(
  p_token text, p_user_id bigint, p_username text, p_old_name text,
  p_old_phone text, p_name text, p_phone text
) returns jsonb language plpgsql security definer
set search_path = pg_catalog, ax, pg_temp as $$
declare
  new_name text := btrim(p_name);
  new_phone text;
begin
  perform ax.require_admin(p_token);
  if char_length(coalesce(new_name, '')) not between 1 and 40
     or new_name !~ '[^[:space:]]' or new_name ~ '[[:cntrl:]]' then
    raise exception '이름을 1~40자로 입력해 주세요.';
  end if;
  new_phone := ax.clean_phone(p_phone);
  if new_phone is null and coalesce(btrim(p_phone), '') <> '' then
    raise exception '전화번호를 확인해 주세요.';
  end if;
  update ax.users
     set name = new_name, phone = new_phone
   where id = p_user_id and username = p_username
     and role in ('student', 'professor')
     and name is not distinct from p_old_name
     and phone is not distinct from p_old_phone;
  if not found then
    raise exception '회원 정보가 변경되었거나 수정할 수 없는 계정입니다. 새로고침 후 다시 확인해 주세요.';
  end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.ax_admin_edit_member(text,bigint,text,text,text,text,text) from public;
grant execute on function public.ax_admin_edit_member(text,bigint,text,text,text,text,text) to anon, authenticated;
notify pgrst, 'reload schema';
commit;
