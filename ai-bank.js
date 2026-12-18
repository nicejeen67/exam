// Shared by all AI EXAM subject pages. No HTML from question authors is rendered.
(() => {
  'use strict';
  const trigger = document.getElementById('genExamBtn');
  if (!trigger || document.getElementById('aiBankOpen')) return;
  const subject = SUBJECT_ID;
  const manager = currentUser.role === 'admin' ||
    (currentUser.role === 'professor' && aiexamSubjectIds(currentUser).includes(subject));
  const rpc = (fn, args) => aiexamRpc(fn, {p_token:aiexamGetToken(), ...args});
  const bank = (action, p={}) => rpc('ax_ai_bank', {p_subject:subject,p_action:action,p});
  const create = (tag, text, cls) => {
    const el = document.createElement(tag);
    if (text != null) el.textContent = text;
    if (cls) el.className = cls;
    return el;
  };
  function button(label, handler, cls) {
    const el = create('button',label,cls);
    el.type='button';
    el.onclick=async () => {
      el.disabled=true;
      try { await handler(); }
      catch(e) { alert(e.message || '요청을 처리하지 못했습니다.'); }
      finally { el.disabled=false; }
    };
    return el;
  }
  function select(items, value, name) {
    const el=create('select');
    el.setAttribute('aria-label',name);
    for(const [k,label] of items) el.add(new Option(label,k,false,String(k)===String(value)));
    return el;
  }
  const weeks = [[0,'전 범위·미분류'],...Array.from({length:15},(_,i)=>[i+1,(i+1)+'주차'])];
  const weekLabel=w=>weeks[w]?.[1] || '미분류';
  const style=create('style',`
  .bank-launch {display:grid;gap:6px;flex-shrink:0}
  .bank-launch #aiBankOpen {background:#91f2d3;color:#102a38;border:0;border-radius:9px;font-size:14px;font-weight:800;padding:10px 14px;cursor:pointer}
  .ai-hero-card:has(.bank-launch){flex-wrap:wrap;gap:8px}
  .ai-hero-card:has(.bank-launch) .ai-hero-info{flex:1 1 160px}
  #aiBank{box-sizing:border-box;margin:auto;width:min(760px,96vw);height:min(750px,92dvh);max-height:94vh;overflow:auto;background:#f6f8fc;color:#192944;border:none;border-radius:18px;padding:0;box-shadow:0 15px 60px #0004;font-size:15px;font-family:inherit;line-height:1.6;word-break:keep-all;overflow-wrap:anywhere}
  #aiBank::backdrop{background:#061329aa}
  #aiBank .bar,#aiBank .row{display:flex;align-items:center;flex-wrap:wrap;gap:8px}
  #aiBank .bar{position:sticky;top:0;z-index:1;justify-content:space-between;padding:14px 18px;background:#14243e;color:white}
  #aiBank h2{font-size:19px;margin:0;color:white}
  #aiBank .body{padding:16px;display:grid;gap:12px}
  #aiBank button,#aiBank select,#aiBank textarea,.bank-flag{border:1px solid #bdcce1;border-radius:8px;background:white;color:#1b3453;padding:8px 11px;font:inherit;font-weight:600;cursor:pointer;min-height:40px}
  #aiBank button:hover,.bank-flag:hover{border-color:#2278bc}
  #aiBank button:disabled{opacity:.6;cursor:wait}
  #aiBank .primary{background:#1457b8;color:white;border-color:#1457b8}
  #aiBank .danger{color:#b12727}
  #aiBank article{margin:10px 0;background:white;border:1px solid #d4deec;border-radius:12px;padding:16px;display:grid;gap:10px}
  #aiBank p{margin:0;white-space:pre-line;font-size:14px;color:#475e77}
  #aiBank strong{white-space:pre-line}
  #aiBank textarea{width:100%;cursor:text;resize:vertical;font-weight:400;box-sizing:border-box}
  #aiBank .notice{padding:12px;background:#e6f0ff;border-radius:9px;color:#1b4479}
  #aiBank .danger-note{color:#9b3020;background:#fff2ec;padding:10px}
  .bank-flag{font-size:13px;margin-top:10px}
  @media(max-width:520px){.bank-launch{grid-template-columns:1fr 1fr;width:100%}.bank-launch .btn{white-space:normal;font-size:12px;padding:6px}#aiBank .body{padding:10px}}
  @media print{.bank-flag,#aiBank{display:none}}
  `);
  document.head.append(style);
  const dlg=create('dialog'); dlg.id='aiBank'; dlg.setAttribute('aria-label','AI 문제은행');
  const bar=create('div',null,'bar'), body=create('div',null,'body');
  bar.append(create('h2','AI 문제은행'),button('닫기',()=>dlg.close()));
  const tabs=create('div',null,'row'), controls=create('div',null,'row');
  const info=create('p',null,'notice'), results=create('div');
  info.setAttribute('role','status');
  body.append(tabs,controls,info,results); dlg.append(bar,body); document.body.append(dlg);
  let mode='list', offset=0, epoch=0;
  const week=select([[-1,'전체 주차'],...weeks],-1,'주차 선택');
  const count=select([5,10,20,40].map(n=>[n,n+'문항']),5,'출제 문항 수');
  const labels={list:'공개 문항',random:'랜덤 모의고사',wrong:'오답 모의고사',generate:'AI 신규 출제'};
  if(manager) Object.assign(labels,{pending:'검토 대기',reports:'신고 관리'});
  const launch=create('div',null,'bank-launch');
  trigger.before(launch);
  const open=button('AI 문제은행',()=>{dlg.showModal(); return show('list');});
  open.id='aiBankOpen';launch.append(trigger,open);
  dlg.onclose=()=>{epoch++;};
  week.onchange=()=>show(mode);
  function scoreText(row) {
    if(!row.tries) return '응시 전 · 난이도 미정';
    const rate=Math.round(100*row.hits/row.tries);
    return '정답률 '+rate+'% ('+row.tries+'회) · '+(row.tries<5?'난이도 집계 중':rate>=80?'하':rate>=50?'중':'상');
  }
  function start(rows,title,shared=false) {
    if(!rows.length) {info.textContent='응시할 문항이 없습니다.';return;}
    const qs=rows.map((q,i)=>({
      id:'bank-'+i, question:q.question,options:q.options,answer:Number(q.answer),
      acceptedAnswers:q.acceptedAnswers, explanation:q.explanation||'',
      source:shared?'AI 문제은행 #'+Number(q.id)+' v'+Number(q.version):''
    }));
    dlg.close();
    openOfficialExamPopup(title+' ('+qs.length+'문항)','AI EXAM · '+title,qs);
  }
  function shuffle(rows) {
    for(let i=rows.length-1;i>0;i--){const j=Math.floor(Math.random()*(i+1));[rows[i],rows[j]]=[rows[j],rows[i]];}
    return rows;
  }
  async function wrongRows(ticket) {
    const files=await rpc('ax_attempts_list',{p_subject:subject,p_scope:'mine'});
    const seen=new Set(), wrong=[];
    for(const f of files.slice(0,20)){
      if(ticket!==epoch) return [];
      const file=await rpc('ax_file_get',{p_id:f.id});
      for(const q of file.questions||[]){
        if(!Array.isArray(q.options)||q.options.length!==5||!q.question) continue;
        const key=JSON.stringify([q.question,q.options]);
        if(seen.has(key)) continue;
        seen.add(key);
        const answers=(Array.isArray(q.acceptedAnswers)&&q.acceptedAnswers.length?q.acceptedAnswers:[q.answer]).map(Number);
        if(!q.studentAnswer||!answers.includes(Number(q.studentAnswer))) wrong.push({...q,acceptedAnswers:answers});
      }
    }
    return wrong;
  }
  async function report(q) {
    const reason=prompt('오류가 있는 보기나 정답, 해설을 알려 주세요. 개인정보는 입력하지 마세요. (500자 이내)');
    if(!reason?.trim())return;
    await bank('report',{id:q.id,version:q.version,reason:reason.trim()});
    alert('담당 교수와 관리자에게 신고가 접수되었습니다.');
  }
  // Keep the report action available after grading, when explanations are visible.
  new MutationObserver(()=>{
    document.querySelectorAll('#officialPaperQuestionsGrid .paper-q-item').forEach((el,i)=>{
      const match=/^AI 문제은행 #(\d+) v(\d+)$/.exec(activeQuestions[i]?.source||'');
      if(match && !el.querySelector('.bank-flag')){
        const q={id:Number(match[1]),version:Number(match[2])};
        el.append(button('문항 오류 신고',()=>report(q),'bank-flag'));
      }
    });
  }).observe(document.getElementById('officialPaperQuestionsGrid'),{childList:true});
  function edit(card,q) {
    card.replaceChildren(create('strong','문항 #'+q.id+' 검토'));
    const fields=[q.question,...q.options,q.explanation].map((v,i)=>{
      const label=create('label',i===0?'문제':i===6?'해설':'보기 '+i);
      const field=create('textarea');field.value=v||'';field.rows=i===0||i===6?3:1;
      label.append(field);card.append(label);return field;
    });
    const answer=select([1,2,3,4,5].map(n=>[n,'정답 '+n+'번']),q.answer,'정답');
    const scope=select(weeks,q.week,'주차 지정');
    const actions=create('div',null,'row');
    const save=async action=>{
      const item={question:fields[0].value,options:fields.slice(1,6).map(f=>f.value),answer:Number(answer.value),explanation:fields[6].value};
      if(!confirm(action==='publish'?'개인정보·정답·해설을 검토했나요? 학생들에게 공개하고 관련 신고를 처리합니다.':'공개를 중단하고 검토 대기에 저장합니다. 관련 신고를 처리할까요?'))return;
      await bank(action,{id:q.id,version:q.version,item,week:Number(scope.value)});
      await show(mode,offset);
    };
    actions.append(scope,answer,button('저장 후 공개',()=>save('publish'),'primary'),button('검토 대기로 저장',()=>save('hold')),button('취소',()=>show(mode,offset)));
    card.append(create('p','내용 변경 시 이전 정답률은 초기화됩니다.'),actions);
    fields[0].focus();
  }
  function cardFor(q) {
    const card=create('article'), actions=create('div',null,'row');
    card.append(create('p','#'+q.id+' · '+weekLabel(q.week)+' · '+scoreText(q)),create('strong',q.question));
    if(q.state==='published'){
      actions.append(button('이 문제 풀기',()=>start([q],'AI 문제은행',true),'primary'),button('오류 신고',()=>report(q)));
    }
    if(manager){
      for(const reason of q.reports||[]) card.append(create('p','신고 · '+reason,'danger-note'));
      actions.append(button('검토·수정',()=>edit(card,q)),button('삭제',async()=>{
        if(!confirm('공용 문제은행에서 이 문항과 신고 내역을 삭제할까요? 개인 기록은 유지됩니다.'))return;
        await bank('delete',{id:q.id,version:q.version}); await show(mode,offset);
      },'danger'));
    }
    card.append(actions);return card;
  }
  async function collect() {
    if(!confirm('이 과목의 기존 생성 문제를 검토 대기에 복사합니다. 삭제한 문항도 원본이 있으면 다시 들어올 수 있습니다. 진행할까요?'))return;
    let after=0, added=0;
    const ticket=epoch;
    do{
      const result=await bank('import',{after});
      after=result.after;added+=result.added;
      if(ticket!==epoch)return;
      info.textContent='과거 생성 문제 확인 중 · '+added+'문항 추가';
    }while(after);
    alert('중복을 제외한 '+added+'문항을 검토 대기에 추가했습니다.');
    week.value='-1';await show('pending');
  }
  async function show(next,skip=0) {
    const ticket=++epoch;
    mode=next;offset=skip;
    tabs.replaceChildren(); controls.replaceChildren();results.replaceChildren();
    for(const [key,label] of Object.entries(labels)){
      const tab=button(label,()=>show(key),key===mode?'primary':'');
      tab.setAttribute('aria-pressed',String(key===mode));tabs.append(tab);
    }
    if(mode==='generate'){
      info.textContent='개인 API 키를 연결하면 과목 전 범위 5문항을 새로 만듭니다. 생성한 문제는 내 폴더에 저장되며 문제은행 연동 시 검토 대기에 자동 등록됩니다. 검토를 통과한 문제만 다른 학생이 풀 수 있습니다.';
      controls.append(button('API 키 설정',()=>{dlg.close();document.getElementById('apiKeyModalBtn').click();}),
        button('AI 신규 출제',()=>{
          if(!hasActiveApiKey()){info.textContent='먼저 API 키 설정에서 연결 테스트 후 저장하세요.';return;}
          dlg.close();trigger.click();
        },'primary'));
      return;
    }
    if(mode==='wrong'){
      info.textContent='이 과목에서 본인이 응시한 최근 20회 중 마지막에 틀리거나 답하지 않은 문제를 모읍니다.';
      controls.append(count,button('오답 모의고사 시작',async()=>{
        info.textContent='내 시험 기록 확인 중…';
        const rows=await wrongRows(ticket);
        if(ticket!==epoch)return;
        if(!rows.length){info.textContent='최근 20회에 복습할 오답이 없습니다.';return;}
        start(shuffle(rows).slice(0,Number(count.value)),'오답 모의고사');
      },'primary'));
      return;
    }
    controls.append(week);
    if(mode==='pending')controls.append(button('기존 생성 문제 가져오기',collect));
    if(mode==='random')controls.append(count);
    info.textContent='문항을 확인하는 중입니다.';
    try {
      const data=await bank(mode==='random'?'list':mode,{week:Number(week.value),offset,limit:mode==='random'?1:10});
      if(ticket!==epoch)return;
      if(!data.total){
        info.textContent=mode==='pending'?'검토할 문항이 없습니다.':mode==='reports'?'접수된 신고가 없습니다.':'이 범위에 공개된 문항이 없습니다. 전체 주차를 선택하거나 기본 모의고사를 풀어 보세요.';
        if(mode==='list'||mode==='random') practice();
        return;
      }
      if(!data.rows.length && offset) return show(mode,Math.max(0,offset-10));
      if(mode==='random'){
        info.textContent='공개된 '+data.total+'문항에서 중복 없이 뽑습니다. 요청한 수보다 적으면 모두 출제합니다.';
        controls.append(button('랜덤 모의고사 시작',async()=>{
          const data=await bank('random',{week:Number(week.value),limit:Number(count.value)});
          if(ticket===epoch)start(data.rows,'랜덤 모의고사',true);
        },'primary'));return;
      }
      info.textContent=labels[mode]+' '+data.total+'문항 · '+(offset+1)+'–'+(offset+data.rows.length)+'번';
      if(mode==='list')controls.append(button('이 페이지 풀기',()=>start(data.rows,'AI 문제은행',true),'primary'));
      if(manager&&mode==='pending')results.append(create('p','검토·수정에서 개인정보, 정답, 해설, 주차를 확인한 후 공개하세요.'));
      data.rows.forEach(q=>results.append(cardFor(q)));
      const pager=create('div',null,'row');
      if(offset)pager.append(button('이전',()=>show(mode,offset-10)));
      if(offset+data.rows.length<data.total)pager.append(button('다음',()=>show(mode,offset+10)));
      results.append(pager);
    }catch(e){
      if(ticket!==epoch)return;
      info.textContent=e.message.includes('DB 함수')?'공용 문제은행 연결 준비 중입니다. 오답 모의고사와 과목 기본 문제는 이용할 수 있습니다.':e.message;
      if(mode==='list'||mode==='random') practice();
    }
  }
  function practice(){
    const rows=examStudyQuestions.questions(subject);
    if(rows.length) results.append(button('과목 기본 모의고사 풀기',()=>start(shuffle(rows),'과목 기본 모의고사'),'primary'));
  }
})();
