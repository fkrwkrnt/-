// 모든 사이트에서 쓰는 '사이트 이동' 버튼. 사이트를 추가하면 여기와 404.html 목록에 한 줄씩 넣으면 돼요.
(() => {
  const SITES = [
    ['/', '🎾', '우리끼리 운동 기록', '테니스 리그'],
    ['/fit/', '💪', '운동·식단 노트', '운동 기록 · 칼로리 · 체형 체크'],
    ['/hangul/', '🧸', '우리집 놀이터', '아이들 한글 · 영어 · 숫자 놀이'],
    ['/invest/', '📈', '머니 전략실', '투자 시뮬 · 대출 계산 · 갈아타기'],
    ['/stock/', '🏆', '우리끼리 투자 리그', '매매 기록 · 실시간 시세 · 주간 순위']
  ];
  const here = location.pathname.replace(/index\.html$/, '');
  const css = document.createElement('style');
  css.textContent = `
.ss-btn{display:inline-flex;align-items:center;gap:6px;border:1px solid currentColor;background:transparent;color:inherit;border-radius:999px;padding:0 12px;height:32px;font-family:inherit;font-weight:700;font-size:12.5px;line-height:1;cursor:pointer;white-space:nowrap;opacity:.8;flex:none}
.ss-bar{position:sticky;top:0;z-index:9;height:44px;background:var(--bg,#fff)}
.ss-bar>div{max-width:var(--ss-w,560px);margin:0 auto;padding:0 16px;height:44px;display:flex;align-items:center;justify-content:flex-end}
.brand,.brand b,#topDate{white-space:nowrap}
@media(max-width:429px){[data-sites] .ss-l{display:none}[data-sites] .ss-btn{padding:0 10px}}
@media(max-width:374px){#topDate{display:none}}
.ss-dim{position:fixed;inset:0;z-index:200;background:rgba(0,0,0,.5);display:flex;align-items:flex-end;justify-content:center}
.ss-box{box-sizing:border-box;width:100%;max-width:480px;max-height:90vh;overflow:auto;background:#f6f3ee;color:#1d2433;border-radius:24px 24px 0 0;padding:20px 16px calc(20px + env(safe-area-inset-bottom));text-align:left;font-family:-apple-system,"Apple SD Gothic Neo","Noto Sans KR",sans-serif}
.ss-top{display:flex;align-items:center;justify-content:space-between;margin:0 4px 14px;font-weight:800;font-size:19px}
.ss-x{border:0;background:#e6e1d8;color:#1d2433;border-radius:999px;height:36px;padding:0 14px;font-family:inherit;font-weight:700;font-size:13px;line-height:1;cursor:pointer}
.ss-a{display:flex;align-items:center;gap:14px;background:#fff;color:#1d2433;border-radius:18px;padding:13px 16px;margin-bottom:10px;text-decoration:none;border:2px solid transparent}
.ss-a i{font-style:normal;font-size:28px;line-height:1}.ss-a b{display:block;font-size:16px;line-height:1.4}.ss-a small{display:block;font-size:13px;line-height:1.4;color:#5f6775}
.ss-a[aria-current]{border-color:#1d2433}.ss-a em{margin-left:auto;font-style:normal;font-size:12px;font-weight:700;white-space:nowrap}
.ss-btn:focus-visible,.ss-x:focus-visible,.ss-a:focus-visible{outline:3px solid #4d8dff;outline-offset:2px}`;
  document.head.appendChild(css);
  const btn = document.createElement('button');
  btn.type = 'button'; btn.className = 'ss-btn'; btn.setAttribute('aria-haspopup', 'dialog'); btn.setAttribute('aria-label', '다른 사이트로 이동');
  btn.innerHTML = '<svg width="13" height="13" viewBox="0 0 14 14" fill="currentColor" aria-hidden="true"><rect width="6" height="6" rx="1.5"/><rect x="8" width="6" height="6" rx="1.5"/><rect y="8" width="6" height="6" rx="1.5"/><rect x="8" y="8" width="6" height="6" rx="1.5"/></svg><span><span class="ss-l">다른 </span>사이트</span>';
  const slot = document.querySelector('[data-sites]');
  if (slot) slot.appendChild(btn);
  else { const bar = document.createElement('div'); bar.className = 'ss-bar'; bar.innerHTML = '<div></div>'; bar.firstChild.appendChild(btn); document.body.prepend(bar); }
  btn.addEventListener('click', () => {
    const d = document.createElement('div'); d.className = 'ss-dim';
    d.innerHTML = `<div class="ss-box" role="dialog" aria-modal="true" aria-label="사이트 이동"><div class="ss-top"><span>어디로 갈까요?</span><button type="button" class="ss-x">닫기</button></div>${SITES.map(([u, i, n, s]) =>
      `<a class="ss-a" href="${u}" ${u === here ? 'aria-current="page"' : ''}><i>${i}</i><span><b>${n}</b><small>${s}</small></span>${u === here ? '<em>지금 여기</em>' : ''}</a>`).join('')}</div>`;
    const close = () => { d.remove(); document.removeEventListener('keydown', key); btn.focus({ preventScroll: true }); };
    const key = e => { if (e.key === 'Escape') close(); };
    d.addEventListener('click', e => {
      e.stopPropagation();
      const cur = e.target.closest('[aria-current]'); if (cur) e.preventDefault();
      if (cur || e.target === d || e.target.closest('.ss-x')) close();
    });
    document.addEventListener('keydown', key);
    document.body.appendChild(d); d.querySelector('.ss-x').focus({ preventScroll: true });
  });
})();
