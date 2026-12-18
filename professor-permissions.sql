-- professor-subjects.sql 실행 후 적용합니다. 신청 내역과 승인 권한을 분리합니다.
begin;
alter table ax.users add column if not exists second_subject_id text references ax.subjects(id);

create or replace function ax.can_manage(u ax.users, p_subject text) returns boolean
language sql immutable as $$
  select coalesce(u.role = 'admin' or
    (u.role = 'professor' and u.status = 'active' and
     (u.subject_id = p_subject or u.second_subject_id = p_subject)), false)
$$;

create or replace function ax.user_json(u ax.users) returns jsonb
language sql stable as $$
  select jsonb_build_object('id', u.id, 'username', u.username, 'name', u.name, 'role', u.role,
    'status', u.status, 'subject_id', u.subject_id,
    'subject_ids', array_remove(array[u.subject_id, u.second_subject_id], null),
    'subject_name', (select name from ax.subjects s where s.id = u.subject_id),
    'created_at', u.created_at)
$$;

create or replace function public.ax_admin_set_subjects(
  p_token text, p_user_id bigint, p_first text, p_second text, p_status text
) returns jsonb language plpgsql security definer
set search_path = pg_catalog, ax, pg_temp as $$
begin
  perform ax.require_admin(p_token);
  if not exists (select 1 from ax.subjects where id = p_first)
     or (p_second is not null and (p_second = p_first or
         not exists (select 1 from ax.subjects where id = p_second))) then
    raise exception '서로 다른 담당 과목을 1~2개 선택해 주세요.';
  end if;
  update ax.users set status = 'active', subject_id = p_first, second_subject_id = p_second
    where id = p_user_id and role = 'professor' and status = p_status
      and p_status in ('pending','active');
  if not found then raise exception '교수 계정 상태를 확인한 뒤 새로고침해 주세요.'; end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.ax_admin_set_subjects(text,bigint,text,text,text) from public;
grant execute on function public.ax_admin_set_subjects(text,bigint,text,text,text) to anon, authenticated;

-- 이전 관리자 화면의 단일 과목 승인 요청은 대기 계정에만 허용합니다.
create or replace function public.ax_admin_approve(p_token text, p_user_id bigint, p_subject text) returns jsonb
language sql security definer set search_path = pg_catalog, ax, pg_temp as $$
  select public.ax_admin_set_subjects(p_token, p_user_id, p_subject, null, 'pending')
$$;

create or replace function public.ax_prof_folder(p_token text, p_username text) returns jsonb
language plpgsql security definer set search_path = ax, extensions, public as $$
declare me ax.users := ax.auth(p_token);
        v_target text := coalesce(nullif(btrim(p_username), ''), me.username);
        v_owner ax.users;
begin
  if me.role = 'student' then perform ax.fail('교수 폴더는 교수·관리자만 사용할 수 있습니다.'); end if;
  if lower(v_target) <> lower(me.username) and me.role <> 'admin' then
    perform ax.fail('다른 교수의 폴더는 관리자만 열람할 수 있습니다.');
  end if;
  select * into v_owner from ax.users where lower(username) = lower(v_target);
  return jsonb_build_object(
    'username', coalesce(v_owner.username, v_target),
    'name', coalesce(v_owner.name, ''),
    'role', v_owner.role,
    'subject_id', v_owner.subject_id,
    'subject_ids', ax.user_json(v_owner)->'subject_ids',
    'subject_name', (select name from ax.subjects where id = v_owner.subject_id),
    'subjects', public.ax_subjects(),
    'materials', (select coalesce(jsonb_agg(jsonb_build_object(
                    'id', m.id, 'path', m.path, 'subject_id', m.subject_id,
                    'subject_name', (select name from ax.subjects s where s.id = m.subject_id),
                    'week_no', m.week_no, 'title', m.title, 'filename', m.filename, 'size', m.size,
                    'uploaded_at', m.uploaded_at) order by m.subject_id, m.week_no, m.uploaded_at desc), '[]'::jsonb)
                  from ax.materials m where lower(m.uploader_username) = lower(v_target)),
    'questions', (select coalesce(jsonb_agg(jsonb_build_object(
                    'id', q.id, 'subject_id', q.subject_id,
                    'subject_name', (select name from ax.subjects s where s.id = q.subject_id),
                    'week_no', q.week_no, 'question', q.question,
                    'options', jsonb_build_array(q.option1, q.option2, q.option3, q.option4, q.option5),
                    'answer', q.answer, 'explanation', q.explanation, 'created_at', q.created_at)
                    order by q.subject_id, q.week_no, q.id), '[]'::jsonb)
                  from ax.exam_questions q where lower(q.creator_username) = lower(v_target)));
end $$;

-- 실제 계정을 변경하지 않고 권한 판정을 검증합니다.
do $$
declare u ax.users;
begin
  u.role := 'professor'; u.status := 'active'; u.subject_id := 'a'; u.second_subject_id := 'b';
  if not ax.can_manage(u,'a') or not ax.can_manage(u,'b') or ax.can_manage(u,'c')
     or ax.user_json(u)->'subject_ids' <> '["a","b"]'::jsonb then
    raise exception '복수 과목 권한 검사 실패';
  end if;
  u.status := 'pending';
  if ax.can_manage(u,'b') then raise exception '승인 대기 권한 검사 실패'; end if;
  u.status := 'active'; u.second_subject_id := null;
  if ax.can_manage(u,'b') is distinct from false then raise exception '단일 과목 권한 검사 실패'; end if;
  u.role := 'student';
  if ax.can_manage(u,'a') then raise exception '학생 권한 검사 실패'; end if;
  u.role := 'admin';
  if not ax.can_manage(u,'c') then raise exception '관리자 권한 검사 실패'; end if;
end $$;
notify pgrst, 'reload schema';
commit;
