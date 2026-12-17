-- AI EXAM 공용 문제은행. 기존 ax 스키마에 추가 적용. 기존 개인 파일은 수정하지 않습니다.
begin;
set local search_path = pg_catalog, ax, extensions, public;
create table if not exists ax.ai_items (
 id bigserial primary key,
 subject_id text not null references ax.subjects(id),
 week int not null default 0 check (week between 0 and 15),
 item jsonb not null, fingerprint text not null,
 state text not null default 'pending' check(state in ('pending','published')),
 version int not null default 1,
 tries bigint not null default 0, hits bigint not null default 0,
 unique(subject_id,fingerprint)
);
create index if not exists ai_items_lookup on ax.ai_items(subject_id,state,week,id);
create table if not exists ax.ai_reports (
 item_id bigint references ax.ai_items(id) on delete cascade,
 reporter bigint references ax.users(id) on delete cascade,
 reason text not null, primary key(item_id,reporter)
);
alter table ax.ai_items enable row level security;
alter table ax.ai_reports enable row level security;
revoke all on ax.ai_items, ax.ai_reports from public, anon, authenticated;

-- Only the four question fields may leave the owner's file.
create or replace function ax.ai_clean(q jsonb) returns jsonb
language plpgsql immutable set search_path=pg_catalog as $$
declare opts jsonb;
begin
 if jsonb_typeof(q->'question') is distinct from 'string'
    or length(trim(q->>'question')) not between 1 and 5000
    or jsonb_typeof(q->'options') is distinct from 'array'
    or coalesce(q->>'answer','') !~ '^[1-5]$'
    or coalesce(jsonb_typeof(q->'explanation'),'string') <> 'string'
    or length(coalesce(q->>'explanation','')) > 6000 then return null; end if;
 if jsonb_array_length(q->'options') <> 5 then return null; end if;
 select jsonb_agg(trim(v#>>'{}') order by n) into opts
 from jsonb_array_elements(q->'options') with ordinality as t(v,n)
 where jsonb_typeof(v)='string' and length(trim(v#>>'{}')) between 1 and 2000
 having count(distinct trim(v#>>'{}'))=5;
 if opts is null then return null; end if;
 return jsonb_build_object('question',trim(q->>'question'),'options',opts,
 'answer',(q->>'answer')::int,'explanation',trim(coalesce(q->>'explanation','')));
end $$;

create or replace function ax.ai_key(q jsonb) returns text
language sql immutable set search_path=pg_catalog as $$
 select md5(jsonb_build_array(regexp_replace(lower(q->>'question'),'[[:space:]]','','g'),
 (select jsonb_agg(s order by s) from
 (select regexp_replace(lower(value),'[[:space:]]','','g') s from jsonb_array_elements_text(q->'options')) t))::text)
$$;

create or replace function ax.ai_collect(f ax.student_files) returns int
language plpgsql set search_path=pg_catalog,ax as $$
declare w int; added int;
begin
 if f.kind <> 'generated' or jsonb_typeof(f.content->'questions') is distinct from 'array' then return 0; end if;
 w := coalesce(substring(f.title from '^\[([0-9]{1,2})[[:space:]]*주차')::int,0);
 if w>15 then w:=0; end if;
 insert into ax.ai_items(subject_id,week,item,fingerprint)
 select f.subject_id,w,clean,ax.ai_key(clean)
 from (select ax.ai_clean(value) clean from jsonb_array_elements(f.content->'questions') limit 200) q
 where clean is not null on conflict(subject_id,fingerprint) do nothing;
 get diagnostics added = row_count;
 return added;
end $$;

create or replace function ax.ai_file_insert() returns trigger
language plpgsql security definer set search_path=pg_catalog,ax as $$
begin
 if new.kind='generated' then perform ax.ai_collect(new);
 elsif new.kind='attempt' and jsonb_typeof(new.content->'questions')='array' then
   update ax.ai_items i set tries=i.tries+1,
     hits=i.hits+case when q->>'studentAnswer'=i.item->>'answer' then 1 else 0 end
   from jsonb_array_elements(new.content->'questions') q
   where i.subject_id=new.subject_id and i.state='published'
     and q->>'source'=('AI 문제은행 #'||i.id::text||' v'||i.version::text)
     and i.item->'question'=q->'question' and i.item->'options'=q->'options';
 end if;
 return new;
end $$;
drop trigger if exists ai_file_insert on ax.student_files;
create trigger ai_file_insert after insert on ax.student_files
 for each row execute function ax.ai_file_insert();

create or replace function public.ax_ai_bank(p_token text,p_subject text,p_action text,p jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog,ax,extensions as $$
declare
 me ax.users := ax.auth(p_token);
 manager boolean := coalesce(ax.can_manage(me,p_subject),false);
 w int := coalesce((p->>'week')::int,-1);
 maxrows int := least(40,greatest(1,coalesce((p->>'limit')::int,10)));
 page_offset int := greatest(0,coalesce((p->>'offset')::int,0));
 target ax.ai_items; clean jsonb; result jsonb; f ax.student_files; added int:=0;
begin
 if not exists(select 1 from ax.subjects where id=p_subject)
    or (me.role='professor' and not manager) then perform ax.fail('접근할 수 없는 과목입니다.'); end if;
 if p_action in ('list','random','pending','reports') then
   if p_action in ('pending','reports') and not manager then perform ax.fail('담당 교수 또는 관리자만 이용할 수 있습니다.'); end if;
   with pool as (
     select i.*, (select count(*) from ax.ai_reports r where r.item_id=i.id) flags
     from ax.ai_items i where i.subject_id=p_subject and (w=-1 or i.week=w)
       and (case when p_action='pending' then i.state='pending'
             when p_action='reports' then exists(select 1 from ax.ai_reports r where r.item_id=i.id)
             else i.state='published' end)
   ), page as (
     select * from pool order by case when p_action='random' then random() end,id desc
     limit maxrows offset page_offset
   )
   select jsonb_build_object('total',(select count(*) from pool),'rows',coalesce(jsonb_agg(
     i.item || jsonb_build_object('id',i.id,'version',i.version,'week',i.week,'state',i.state,
     'tries',i.tries,'hits',i.hits,'reports',case when manager then
       (select jsonb_agg(reason) from ax.ai_reports where item_id=i.id) end)
   ),'[]'::jsonb)) into result from page i;
   return result;
 end if;
 if p_action='report' then
   select * into target from ax.ai_items where subject_id=p_subject and id=(p->>'id')::bigint
     and state='published' and version=(p->>'version')::int for share;
   if not found or length(trim(coalesce(p->>'reason',''))) not between 1 and 500 then
     perform ax.fail('문항을 다시 확인하고 신고 내용을 1~500자로 입력하세요.'); end if;
   insert into ax.ai_reports values(target.id,me.id,trim(p->>'reason'))
   on conflict(item_id,reporter) do update set reason=excluded.reason;
   return jsonb_build_object('ok',true);
 end if;
 if not manager then perform ax.fail('담당 교수 또는 관리자만 이용할 수 있습니다.'); end if;
 if p_action='import' then
   for f in select * from ax.student_files where subject_id=p_subject and kind='generated'
     and id>coalesce((p->>'after')::bigint,0) order by id limit 100 loop
     added:=added+ax.ai_collect(f);
     result:=to_jsonb(f.id);
   end loop;
   return jsonb_build_object('added',added,'after',result);
 end if;
 select * into target from ax.ai_items where subject_id=p_subject and id=(p->>'id')::bigint
    and version=(p->>'version')::int for update;
 if not found then perform ax.fail('이미 변경된 문항입니다. 목록을 다시 열어 주세요.'); end if;
 if p_action='delete' then delete from ax.ai_items where id=target.id;
 elsif p_action in ('publish','hold') then
   clean:=ax.ai_clean(p->'item');
   if clean is null or w not between 0 and 15 then perform ax.fail('문제와 서로 다른 보기 5개, 정답, 주차를 확인하세요.'); end if;
   update ax.ai_items set item=clean,week=w,fingerprint=ax.ai_key(clean),
     state=case when p_action='publish' then 'published' else 'pending' end,
     version=version+1, tries=case when item=clean then tries else 0 end,
     hits=case when item=clean then hits else 0 end where id=target.id;
   delete from ax.ai_reports where item_id=target.id;
 else perform ax.fail('지원하지 않는 작업입니다.'); end if;
 return jsonb_build_object('ok',true);
exception when unique_violation then perform ax.fail('이미 등록된 문항입니다.');
end $$;
revoke all on function ax.ai_clean(jsonb),ax.ai_key(jsonb),ax.ai_collect(ax.student_files),ax.ai_file_insert() from public,anon,authenticated;
revoke all on function public.ax_ai_bank(text,text,text,jsonb) from public;
grant execute on function public.ax_ai_bank(text,text,text,jsonb) to anon,authenticated;
-- Run isolation and scoring checks in a subtransaction. Roll back only the test fixtures.
do $check$
declare
 tag text:=substr(md5(random()::text||clock_timestamp()::text),1,12);
 sub text:='test_'||tag; student_token text:=md5(random()::text||tag);
 teacher_token text:=md5(random()::text||tag);
 uid bigint; item jsonb; rowdata jsonb; res jsonb; payload jsonb;
begin
 begin
  insert into ax.subjects(id,name) values(sub,sub);
  insert into ax.users(username,password_hash,name,role) values('s'||tag,'!','qa','student') returning id into uid;
  insert into ax.sessions(token_hash,user_id,expires_at) values(encode(digest(student_token,'sha256'),'hex'),uid,now()+interval '1 minute');
  insert into ax.users(username,password_hash,name,role,subject_id) values('t'||tag,'!','qa','professor',sub) returning id into uid;
  insert into ax.sessions(token_hash,user_id,expires_at) values(encode(digest(teacher_token,'sha256'),'hex'),uid,now()+interval '1 minute');
  item:='{"question":"검증용 문제","options":["가","나","다","라","마"],"answer":1,"explanation":"해설","private":"hidden"}'::jsonb;
  perform public.ax_generated_save(student_token,jsonb_build_object('subject_id',sub,'title','[2주차] AI생성문제',
    'questions',jsonb_build_array(item,item,item||'{"answer":9}'::jsonb)));
  res:=public.ax_ai_bank(student_token,sub,'list','{}');
  if res->>'total' is distinct from '0' then raise exception 'pending item exposed'; end if;
  res:=public.ax_ai_bank(teacher_token,sub,'pending','{"week":2}');
  rowdata:=res->'rows'->0;
  if res->>'total' is distinct from '1' or rowdata ? 'private' then raise exception 'collection check failed'; end if;
  payload:=jsonb_build_object('id',rowdata->'id','version',1,'week',2,'item',rowdata);
  begin
    perform public.ax_ai_bank(student_token,sub,'publish',payload);
    raise exception using errcode='XX000',message='permission check failed';
  exception when sqlstate 'P0001' then null; end;
  perform public.ax_ai_bank(teacher_token,sub,'publish',payload);
  res:=public.ax_ai_bank(student_token,sub,'random','{}');
  if res->>'total' is distinct from '1' then raise exception 'publication check failed'; end if;
  perform public.ax_attempt_save(student_token,jsonb_build_object('subject_id',sub,'title','test','total_questions',1,'correct_count',1,'score',100,
    'questions',jsonb_build_array(item||jsonb_build_object('studentAnswer',1,'source','AI 문제은행 #'||(rowdata->>'id')||' v2'))));
  perform public.ax_ai_bank(student_token,sub,'report',payload||'{"version":2,"reason":"check"}'::jsonb);
  res:=public.ax_ai_bank(teacher_token,sub,'reports','{}');
  if res#>>'{rows,0,hits}' is distinct from '1' then raise exception 'score or report check failed'; end if;
  perform public.ax_ai_bank(teacher_token,sub,'delete',payload||'{"version":2}'::jsonb);
  raise exception using errcode='ZX001',message='rollback test fixtures';
 exception when sqlstate 'ZX001' then null;
 end;
end $check$;
notify pgrst,'reload schema';
commit;
