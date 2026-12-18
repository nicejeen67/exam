-- password-reset.sql 적용 후 Supabase SQL Editor에서 한 번 실행합니다.
begin;
alter table ax.users add column if not exists requested_subject_ids text[];

-- 두 과목 신청 시 기존 가입 처리와 신청 과목 저장을 한 트랜잭션에서 수행합니다.
create or replace function public.ax_register_two_subjects(p jsonb, p_second text)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, ax, pg_temp as $$
declare
  ids text[] := array[p->>'subject_id', p_second];
  result jsonb;
begin
  if p->>'role' is distinct from 'professor'
     or (select count(*) from ax.subjects where id = any(ids)) <> 2 then
    raise exception '서로 다른 담당 과목 2개를 선택해 주세요.';
  end if;
  result := public.ax_register_with_phone(p);
  if result ? 'error' then return result; end if;
  update ax.users set requested_subject_ids = ids
   where username = btrim(p->>'username') and role = 'professor' and status = 'pending';
  if not found then raise exception '담당 과목을 저장하지 못했습니다.'; end if;
  return result;
end $$;
revoke all on function public.ax_register_two_subjects(jsonb,text) from public;
grant execute on function public.ax_register_two_subjects(jsonb,text) to anon, authenticated;

create or replace function public.ax_admin_users(p_token text, p_kind text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ax, pg_temp as $$
declare me ax.users := ax.require_admin(p_token);
begin
  return (select coalesce(jsonb_agg(ax.user_json(u) || jsonb_build_object(
            'phone', u.phone, 'requested_subject_ids', u.requested_subject_ids,
            'file_count', (select count(*) from ax.student_files f where f.owner_id = u.id)) order by u.created_at desc), '[]'::jsonb)
            from ax.users u
           where (p_kind = 'pending-professors' and u.role = 'professor' and u.status = 'pending')
              or (p_kind = 'professors' and u.role = 'professor')
              or (p_kind = 'students' and u.role = 'student')
              or (p_kind = 'admins' and u.role = 'admin'));
end $$;
notify pgrst, 'reload schema';
commit;
