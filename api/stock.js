// 우리끼리 투자 리그 시세·검색 도우미 (Vercel 서버 함수, 무료)
// 네이버 증권·업비트·야후 공개 시세를 대신 가져와요. 브라우저에서 바로 부르면 막히는 곳(CORS)이 있어서 여기서 받아 줍니다.
// 같은 주소 응답은 Vercel이 3분 동안 저장해 두므로, 모두가 같은 시세로 순위를 보게 돼요.

const SB_URL = 'https://yldhoewigvggvhigvgia.supabase.co';
const SB_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InlsZGhvZXdpZ3ZnZ3ZoaWd2Z2lhIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTQ1MDY4MzYsImV4cCI6MjExMDA4MjgzNn0.MtCAPd7Jrp71YCDJnR00U55bMMixSym8fEK22VdWaAw';
const UA = 'Mozilla/5.0 (compatible; league-price/1.0)';
const GOLD = 'M04020000';

const num = v => { if (v == null) return null; const n = Number(String(v).replace(/,/g, '')); return isFinite(n) && n > 0 ? n : null; };
async function getJSON(url, ms = 8000) {
  const ctl = new AbortController(); const t = setTimeout(() => ctl.abort(), ms);
  try {
    const r = await fetch(url, { headers: { 'User-Agent': UA, 'Accept': 'application/json' }, signal: ctl.signal });
    if (!r.ok) throw new Error('HTTP ' + r.status);
    return await r.json();
  } finally { clearTimeout(t); }
}
const chunk = (a, n) => { const o = []; for (let i = 0; i < a.length; i += n) o.push(a.slice(i, i + n)); return o; };

// 정규장이면 현재가, 아니면 시간외(넥스트레이드·프리/애프터) 가격, 다 닫혔으면 마지막 가격
function pickStock(d) {
  const reg = num(d.closePrice);
  const o = d.overMarketPriceInfo || null;
  if (d.marketStatus === 'OPEN') return { p: reg, st: 'open' };
  if (o && num(o.overPrice)) return { p: num(o.overPrice), st: o.overMarketStatus === 'OPEN' ? 'ext' : 'close' };
  return { p: reg, st: 'close' };
}

async function quoteKr(codes) {
  const out = {};
  for (const c of chunk(codes, 20)) {
    try {
      const j = await getJSON('https://polling.finance.naver.com/api/realtime/domestic/stock/' + c.map(encodeURIComponent).join(','));
      for (const d of j.datas || []) { const q = pickStock(d); if (q.p) out['kr:' + d.itemCode] = { ...q, n: d.stockName }; }
    } catch (e) { /* 일부 실패는 '시세 없음'으로 */ }
  }
  return out;
}
async function quoteUs(codes) {
  const out = {};
  for (const c of chunk(codes, 20)) {
    try {
      const j = await getJSON('https://polling.finance.naver.com/api/realtime/worldstock/stock/' + c.map(encodeURIComponent).join(','));
      for (const d of j.datas || []) { const q = pickStock(d); if (q.p) out['us:' + d.reutersCode] = { ...q, n: d.stockName }; }
    } catch (e) {}
  }
  return out;
}
async function quoteCoin(codes) {
  const out = {};
  for (const c of chunk(codes, 50)) {
    try {
      const j = await getJSON('https://api.upbit.com/v1/ticker?markets=' + c.map(encodeURIComponent).join(','));
      for (const d of j) if (num(d.trade_price)) out['coin:' + d.market] = { p: num(d.trade_price), st: 'open' };
    } catch (e) {}
  }
  return out;
}
async function quoteGold() {
  try {
    const d = await getJSON('https://api.stock.naver.com/marketindex/metals/' + GOLD);
    const p = num(d.closePrice); if (p) return { ['gold:' + GOLD]: { p, st: d.marketStatus === 'OPEN' ? 'open' : 'close', n: '금현물' } };
  } catch (e) {}
  return {};
}
async function fxNow() {
  try { const d = await getJSON('https://api.stock.naver.com/marketindex/exchange/FX_USDKRW'); const v = num(d.closePrice); if (v) return v; } catch (e) {}
  try { const j = await getJSON('https://query1.finance.yahoo.com/v8/finance/chart/KRW=X?range=1d&interval=1h'); const v = num(j.chart.result[0].meta.regularMarketPrice); if (v) return v; } catch (e) {}
  return null;
}

async function quotes(keys) {
  const g = { kr: [], us: [], coin: [], gold: [] };
  for (const k of keys) {
    const i = k.indexOf(':'); if (i < 1) continue;
    const a = k.slice(0, i), c = k.slice(i + 1);
    if (g[a] && c && c.length <= 30 && /^[A-Za-z0-9._\-]+$/.test(c) && !g[a].includes(c)) g[a].push(c);
  }
  const parts = await Promise.all([
    g.kr.length ? quoteKr(g.kr) : {}, g.us.length ? quoteUs(g.us) : {},
    g.coin.length ? quoteCoin(g.coin) : {}, g.gold.length ? quoteGold() : {}, fxNow()
  ]);
  return { t: new Date().toISOString(), fx: parts[4], items: Object.assign({}, parts[0], parts[1], parts[2], parts[3]) };
}

async function heldKeys() {
  try {
    const r = await fetch(SB_URL + '/rest/v1/sl_symbols?select=asset,code', { headers: { apikey: SB_KEY, Authorization: 'Bearer ' + SB_KEY } });
    if (!r.ok) return [];
    return (await r.json()).map(x => x.asset + ':' + x.code);
  } catch (e) { return []; }
}

let coinList = null, coinAt = 0;
async function search(q, t) {
  q = String(q || '').trim().slice(0, 30); if (!q) return [];
  const ql = q.toLowerCase();
  if (t === 'coin') {
    if (!coinList || Date.now() - coinAt > 6 * 3600e3) { coinList = (await getJSON('https://api.upbit.com/v1/market/all')).filter(m => m.market.startsWith('KRW-')); coinAt = Date.now(); }
    return coinList.filter(m => m.korean_name.toLowerCase().includes(ql) || m.english_name.toLowerCase().includes(ql) || m.market.slice(4).toLowerCase().startsWith(ql))
      .map(m => { const sym = m.market.slice(4).toLowerCase(), kn = m.korean_name.toLowerCase(), en = m.english_name.toLowerCase();
        return [m, sym === ql ? 0 : kn === ql ? 1 : sym.startsWith(ql) ? 2 : kn.startsWith(ql) ? 3 : en.startsWith(ql) ? 4 : 5]; })
      .sort((x, y) => x[1] - y[1] || x[0].korean_name.length - y[0].korean_name.length).map(x => x[0])
      .slice(0, 15).map(m => ({ asset: 'coin', code: m.market, name: m.korean_name, sub: m.market.slice(4) + ' · 업비트' }));
  }
  const out = [];
  if (t === 'kr' && /^(금|골드|gold|금현물|krx금)/i.test(q)) out.push({ asset: 'gold', code: GOLD, name: '금현물', sub: 'KRX 금 99.99 · 1g 단위' });
  const j = await getJSON('https://ac.stock.naver.com/ac?q=' + encodeURIComponent(q) + '&target=stock,etf');
  for (const it of j.items || []) {
    if (t === 'kr' && it.nationCode === 'KOR' && /^[0-9A-Z]{6}$/.test(it.code)) out.push({ asset: 'kr', code: it.code, name: it.name, sub: it.code + ' · ' + (it.typeName || '') });
    if (t === 'us' && it.nationCode === 'USA' && it.reutersCode) out.push({ asset: 'us', code: it.reutersCode, name: it.name, sub: it.code + ' · ' + (it.typeName || '') });
  }
  return out.slice(0, 15);
}

// 체결 시점 원/달러 환율 (야후 1시간 봉 → 일봉 → 네이버 일별 → 지금 환율)
async function fxAt(at) {
  const t = Math.floor(new Date(at).getTime() / 1000);
  if (!isFinite(t)) return { fx: await fxNow(), src: 'now' };
  const now = Date.now() / 1000;
  if (now - t < 1800) return { fx: await fxNow(), src: 'now' };
  const tryChart = async (interval, back) => {
    const j = await getJSON(`https://query1.finance.yahoo.com/v8/finance/chart/KRW=X?period1=${t - back}&period2=${t + 60}&interval=${interval}`);
    const r = j.chart.result[0]; const ts = r.timestamp || []; const cl = r.indicators.quote[0].close || [];
    for (let i = ts.length - 1; i >= 0; i--) if (ts[i] <= t + 60 && num(cl[i])) return num(cl[i]);
    return null;
  };
  try { if (now - t < 700 * 86400) { const v = await tryChart('1h', 5 * 86400); if (v) return { fx: Math.round(v * 100) / 100, src: 'yahoo-1h' }; } } catch (e) {}
  try { const v = await tryChart('1d', 10 * 86400); if (v) return { fx: Math.round(v * 100) / 100, src: 'yahoo-1d' }; } catch (e) {}
  try {
    const day = new Date((t + 9 * 3600) * 1000).toISOString().slice(0, 10);
    const a = await getJSON('https://api.stock.naver.com/marketindex/exchange/FX_USDKRW/prices?page=1&pageSize=60');
    const hit = a.find(x => x.localTradedAt <= day); if (hit && num(hit.closePrice)) return { fx: num(hit.closePrice), src: 'naver-day' };
  } catch (e) {}
  return { fx: await fxNow(), src: 'now' };
}

// ---- 시장: 지수 카드와 시가총액 지도 (네이버 증권) ----
const fnum = v => { const n = Number(String(v ?? '').replace(/,/g, '')); return String(v ?? '') !== '' && isFinite(n) ? n : null; };
const IDX = [['KOSPI', '코스피', 'domestic'], ['KOSDAQ', '코스닥', 'domestic'], ['.NDX', '나스닥 100'], ['.INX', 'S&P 500'], ['.VIX', 'VIX'], ['.SOX', '필라델피아 반도체'], ['.DJI', '다우존스']];
const clock = s => Date.UTC(+s.slice(0, 4), +s.slice(4, 6) - 1, +s.slice(6, 8), +s.slice(8, 10), +s.slice(10, 12));
async function indexes() {
  const a = await Promise.all(IDX.map(async ([code, n, kind]) => {
    try {
      const d = await getJSON(`https://api.stock.naver.com/chart/${kind || 'foreign'}/index/${code}?periodType=day`);
      const ps = (d.priceInfos || []).filter(x => fnum(x.currentPrice)); const prev = fnum(d.lastClosePrice);
      if (!ps.length || !prev) return null;
      const p = ps[ps.length - 1].currentPrice, o = clock(d.openTime), len = Math.max(1, clock(d.closeTime) - o), step = Math.max(1, Math.ceil(ps.length / 60));
      const pts = ps.filter((x, i) => i % step === 0 || i === ps.length - 1).map(x => [Math.round(Math.min(1, Math.max(0, (clock(x.localDateTime) - o) / len)) * 1000) / 1000, x.currentPrice]);
      return { code, n, kr: !!kind, p, prev, r: (p / prev - 1) * 100, st: d.marketStatus === 'OPEN' ? 'open' : 'close', day: d.tradeBaseAt, pts, url: `https://m.stock.naver.com/${kind ? 'domestic' : 'worldstock'}/index/${code}` };
    } catch (e) { return null; }
  }));
  const items = a.filter(Boolean); if (!items.length) throw new Error('no index');
  return { t: new Date().toISOString(), items };
}
// 미국 업종은 네이버 업종 코드 앞 6자리로 묶어요
const USG = { 571010: '반도체', 571060: 'IT하드웨어', 571020: 'IT하드웨어', 572010: '소프트웨어', 572030: '온라인서비스', 551010: '은행', 551020: '증권·투자', 562010: '제약', 561010: '의료기기', 561020: '의료기기', 501020: '석유·가스', 501030: '석유·가스', 591010: '전력', 531010: '자동차', 534020: '유통', 543010: '유통', 534030: '유통', 574010: '통신', 521010: '항공우주·방위', 541010: '식음료', 541020: '식음료', 533010: '여행·외식' };
const row = (x, g) => ({ n: x.stockName, c: x.itemCode || x.symbolCode, p: fnum(x.closePrice), r: fnum(x.fluctuationsRatio), v: fnum(x.marketValue), g: g || null, url: x.endUrl || '' });
const okRow = x => x.p && x.r != null && x.v;
async function market(nation, ind) {
  const t = new Date().toISOString(), byCap = (a, b) => b.v - a.v;
  if (nation === 'us') {
    const js = await Promise.all(['NASDAQ', 'NYSE'].map(e => getJSON(`https://api.stock.naver.com/stock/exchange/${e}/marketValue?page=1&pageSize=60`)));
    const src = js.flatMap(j => j.stocks || []);
    const list = src.map(x => row(x, USG[((x.industryCodeType || {}).code || '').slice(0, 6)])).filter(okRow).sort(byCap);
    const g = {}; for (const x of list) if (x.g) (g[x.g] = g[x.g] || []).push(x);
    const inds = Object.entries(g).filter(e => e[1].length > 1).map(([k, a]) => { const w = a.reduce((s, x) => s + x.v, 0); return { k, n: k, w, r: a.reduce((s, x) => s + x.r * x.v, 0) / w }; }).sort((a, b) => b.w - a.w).map(({ k, n, r }) => ({ k, n, r }));
    return { t, st: src.some(x => x.marketStatus === 'OPEN') ? 'open' : 'close', at: (src[0] || {}).localTradedAt, list, inds };
  }
  if (ind) {
    const u = p => `https://m.stock.naver.com/api/stocks/industry/${ind}?page=${p}&pageSize=100`;
    const j = await getJSON(u(1)); let s = j.stocks || [];
    if (j.totalCount > 100) s = s.concat((await getJSON(u(2))).stocks || []);
    return { t, list: s.map(x => row(x)).filter(okRow).sort(byCap).slice(0, 40) };
  }
  const [a, b, c] = await Promise.all([getJSON('https://m.stock.naver.com/api/stocks/marketValue/KOSPI?page=1&pageSize=50'), getJSON('https://m.stock.naver.com/api/stocks/marketValue/KOSDAQ?page=1&pageSize=10'), getJSON('https://m.stock.naver.com/api/stocks/industry?page=1&pageSize=100').catch(() => ({ groups: [] }))]);
  const src = [...(a.stocks || []), ...(b.stocks || [])].filter(x => x.stockEndType === 'stock');
  const inds = KRG.map(([no, n]) => { const x = (c.groups || []).find(y => y.no === no); return x && { k: String(no), n, r: fnum(x.changeRate) }; }).filter(x => x && x.r != null);
  return { t, st: src.some(x => x.marketStatus === 'OPEN') ? 'open' : 'close', at: (src[0] || {}).localTradedAt, list: src.map(x => row(x)).filter(okRow).sort(byCap), inds };
}
const KRG = [[278, '반도체'], [273, '자동차'], [283, '2차전지·전기제품'], [301, '은행'], [261, '제약'], [286, '바이오'], [291, '조선'], [284, '방산·우주'], [306, '전기장비'], [287, '소프트웨어'], [300, '인터넷'], [321, '증권'], [272, '화학'], [304, '철강'], [279, '건설'], [263, '게임'], [266, '화장품'], [285, '엔터']];

async function handler(req, res) {
  const url = new URL(req.url, 'http://x');
  const a = url.searchParams.get('a') || 'prices';
  const send = (code, body, cache) => {
    res.statusCode = code;
    res.setHeader('Content-Type', 'application/json; charset=utf-8');
    res.setHeader('Cache-Control', cache || 'no-store');
    res.end(JSON.stringify(body));
  };
  try {
    if (a === 'prices') {
      const extra = (url.searchParams.get('extra') || '').split(',').filter(Boolean).slice(0, 60);
      const keys = [...new Set([...(await heldKeys()), ...extra])];
      const fresh = url.searchParams.has('fresh');
      return send(200, await quotes(keys), fresh ? 'no-store' : 'public, max-age=0, s-maxage=180, stale-while-revalidate=60');
    }
    if (a === 'quote') {
      const keys = (url.searchParams.get('k') || '').split(',').filter(Boolean).slice(0, 20);
      return send(200, await quotes(keys), 'public, max-age=0, s-maxage=60');
    }
    if (a === 'index') return send(200, await indexes(), 'public, max-age=0, s-maxage=180, stale-while-revalidate=60');
    if (a === 'market') {
      const n = url.searchParams.get('n') === 'us' ? 'us' : 'kr', ind = url.searchParams.get('ind');
      if (ind && !KRG.some(x => String(x[0]) === ind)) return send(400, { error: 'unknown industry' });
      return send(200, await market(n, n === 'kr' ? ind : null), 'public, max-age=0, s-maxage=180, stale-while-revalidate=60');
    }
    if (a === 'search') return send(200, { items: await search(url.searchParams.get('q'), url.searchParams.get('t')) }, 'public, max-age=300, s-maxage=3600');
    if (a === 'fx') {
      const at = url.searchParams.get('at') || new Date().toISOString();
      const r = await fxAt(at);
      const old = Date.now() - new Date(at).getTime() > 86400e3;
      return send(200, r, old ? 'public, max-age=86400, s-maxage=86400' : 'public, max-age=0, s-maxage=300');
    }
    return send(400, { error: 'unknown action' });
  } catch (e) {
    return send(502, { error: '시세를 가져오지 못했어요.' });
  }
}
module.exports = handler;
module.exports.quotes = quotes; module.exports.search = search; module.exports.fxAt = fxAt; module.exports.indexes = indexes; module.exports.market = market;
