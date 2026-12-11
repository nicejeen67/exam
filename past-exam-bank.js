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

  return { rpc, answers, isCorrect, catalog, questions, showPapers };
})();
