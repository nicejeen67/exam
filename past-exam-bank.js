const pastExamBank = (() => {
  function rpc(name, args = {}) {
    return aiexamRpc(name, { p_token: aiexamGetToken(), ...args });
  }

  function answers(question) {
    return question.acceptedAnswers || [question.answer];
  }

  function isCorrect(question, picked) {
    return picked != null && answers(question).includes(Number(picked));
  }

  async function catalog(subject) {
    try {
      return await rpc('ax_past_bank_catalog', { p_subject: subject });
    } catch (error) {
      console.warn('기출문제 은행 목록을 불러오지 못했습니다.', error);
      return { papers: [], weeks: {}, unavailable: true };
    }
  }

  async function questions(subject, { paper = null, week = null }) {
    const rows = await rpc('ax_past_bank_questions', { p_subject: subject, p_paper: paper, p_week: week });
    return rows.map(row => ({
      ...row,
      source: `${Number(row.year)}년 ${row.form === 'B' ? 'B' : 'A'}형 ${Number(row.number)}번`,
      explanation: row.explanation || '등록된 해설이 없습니다.'
    }));
  }

  async function weekQuestions(subject, week, hasBankQuestions) {
    const legacyRequest = fetch(`${AIEXAM_API}/exam-questions?subject_id=${encodeURIComponent(subject)}&week_no=${week}`, {
      headers: { Authorization: `Bearer ${aiexamGetToken()}` }
    }).then(response => {
      if (!response.ok) throw new Error('주차에 직접 등록된 기출문제를 불러오지 못했습니다.');
      return response.json();
    }).then(rows => rows.map(row => ({
      id: row.id,
      question: row.question,
      options: [row.option1, row.option2, row.option3, row.option4, row.option5],
      answer: row.answer,
      explanation: row.explanation
    })));
    const [legacy, bank] = await Promise.allSettled([
      legacyRequest, hasBankQuestions ? questions(subject, { week }) : Promise.resolve([])
    ]);
    const combined = [...(legacy.value || []), ...(bank.value || [])];
    if (!combined.length && (legacy.status === 'rejected' || bank.status === 'rejected')) {
      throw legacy.reason || bank.reason;
    }
    return combined;
  }

  function timerModes(select, subject, getWeek) {
    const modes = new Map();
    const perSession = 200; // Existing attempt storage supports up to 200 answers.
    let changedByStudent = false;
    select.addEventListener('change', event => { if (event.isTrusted) changedByStudent = true; });

    function add(group, value, title, count, scope) {
      const option = document.createElement('option');
      option.value = value;
      option.textContent = `${title} (${count}문항)`;
      group.append(option);
      modes.set(value, { title, count, ...scope });
    }

    const ready = catalog(subject).then(bank => {
      const yearly = document.createElement('optgroup');
      yearly.label = '연도별 기출시험';
      for (const paper of bank.papers) {
        add(yearly, `PAST_PAPER_${paper.id}`, `${paper.year}년 ${paper.form}형 기출시험`, paper.count, { paper: paper.id });
      }
      if (bank.papers.length) {
        const combined = document.createElement('optgroup');
        combined.label = '과목 전체 기출';
        const total = bank.papers.reduce((sum, paper) => sum + Number(paper.count), 0);
        add(combined, 'PAST_MOCK', '전 연도 기출 모의고사', Math.min(total, 40), { mock: true });
        const parts = Math.ceil(total / perSession);
        for (let i = 0; i < parts; i++) {
          const label = parts === 1 ? '과목 전체 공개 기출' : `과목 전체 공개 기출 ${i + 1}/${parts}회차`;
          add(combined, `PAST_ALL_${i}`, label, Math.min(perSession, total - i * perSession), { part: i });
        }
        select.prepend(yearly, combined);
        if (!changedByStudent && select.value === 'CURRENT_CHAPTER') {
          select.value = `PAST_PAPER_${bank.papers[0].id}`;
          select.dispatchEvent(new Event('change'));
        }
      }
      return bank;
    });

    async function launch(mode) {
      const bank = await ready;
      if (mode === 'CURRENT_CHAPTER') {
        const week = getWeek();
        if (!week || week.isExam) throw new Error('시험 주차를 제외한 강의 주차를 선택해 주세요.');
        const exam = await weekQuestions(subject, week.weekNo, Boolean(bank.weeks[week.weekNo]));
        if (!exam.length) throw new Error('이 주차에 공개된 기출문제가 없습니다. 시험 모드에서 연도별 기출시험을 선택해 주세요.');
        return { title: `[${week.name}] 기출문제 실전 모의고사`, exam };
      }
      const entry = modes.get(mode);
      if (!entry) throw new Error('응시할 시험 모드를 다시 선택해 주세요.');
      let exam;
      if (entry.paper != null) {
        exam = await questions(subject, { paper: entry.paper });
      } else {
        const all = (await Promise.all(bank.papers.map(paper => questions(subject, { paper: paper.id })))).flat();
        if (entry.mock) {
          for (let i = all.length - 1; i > 0; i--) {
            const j = Math.floor(Math.random() * (i + 1));
            [all[i], all[j]] = [all[j], all[i]];
          }
          exam = all.slice(0, 40);
        } else {
          exam = all.slice(entry.part * perSession, (entry.part + 1) * perSession);
        }
      }
      if (!exam.length) throw new Error('현재 공개된 문항이 없습니다. 기출문제 풀기에서 다른 시험을 선택해 주세요.');
      return { title: entry.title, exam };
    }

    return { launch, count: mode => modes.get(mode)?.count };
  }

  function showPapers(container, subject, papers, start, onError) {
    const yearList = document.createElement('section');
    yearList.setAttribute('aria-label', '연도별 기출시험');
    const yearTitle = document.createElement('h3');
    yearTitle.textContent = '연도별 기출시험';
    yearList.append(yearTitle);
    if (!papers.length) yearList.append(document.createTextNode('검토가 완료되어 공개된 시험지가 아직 없습니다.'));
    for (const paper of papers) {
      const row = document.createElement('div');
      row.className = 'exam-quiz-week-item';
      const label = document.createElement('span');
      label.className = 'eq-title';
      label.textContent = `${paper.year}년 ${paper.form}형`;
      const count = document.createElement('span');
      count.className = 'eq-count';
      count.textContent = `검토 완료 ${paper.count}문항`;
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'eq-go-btn';
      button.textContent = '응시하기';
      button.onclick = async () => {
        button.disabled = true;
        try {
          const exam = await questions(subject, { paper: paper.id });
          if (!exam.length) throw new Error('응시할 수 있는 문항이 없습니다.');
          start(`${label.textContent} 기출시험`, exam);
        } catch (error) {
          onError(error.message);
        } finally {
          button.disabled = false;
        }
      };
      row.append(label, count, button);
      yearList.append(row);
    }
    container.prepend(yearList);
  }

  return { rpc, answers, isCorrect, catalog, questions, weekQuestions, timerModes, showPapers };
})();
