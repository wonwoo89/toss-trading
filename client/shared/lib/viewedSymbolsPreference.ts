/**
 * 조회한 종목 이력 (localStorage 영속 + 커스텀 이벤트로 컴포넌트 간 동기화).
 * 종목 화면에 진입할 때마다(검색·보유 종목·칩바·단축키 등 경로 무관) 기록하고,
 * 보유 종목 패널의 '최근' 탭에서 최신순으로 보여준다.
 * 검색창 최근 검색 칩(recentSearchPreference, 최대 10개)과는 별개다.
 */

export interface ViewedSymbolEntry {
  symbol: string;
  /** 한글 종목명 — 아직 조회 전이면 없음. */
  name?: string;
}

const KEY = 'toss-trading:viewed-symbols';
const EVENT = 'toss-trading:viewed-symbols-change';
const MAX_ENTRIES = 100;

// useSyncExternalStore 의 getSnapshot 은 변경이 없으면 같은 참조를 돌려줘야 하므로
// 모듈 레벨 캐시를 유지한다(쓰기 시에만 새 배열로 교체 + 이벤트 발행).
let cache: ViewedSymbolEntry[] | null = null;

function load(): ViewedSymbolEntry[] {
  try {
    const raw = localStorage.getItem(KEY);
    if (!raw) return [];
    const parsed: unknown = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    return parsed
      .filter((e): e is ViewedSymbolEntry => typeof e?.symbol === 'string')
      .slice(0, MAX_ENTRIES);
  } catch {
    return [];
  }
}

export function getViewedSymbols(): ViewedSymbolEntry[] {
  if (cache === null) cache = load();
  return cache;
}

function commit(next: ViewedSymbolEntry[]) {
  cache = next;
  try {
    localStorage.setItem(KEY, JSON.stringify(next));
  } catch {
    // 저장 실패 무시(프라이빗 모드 등) — 세션 내 캐시로만 동작
  }
  window.dispatchEvent(new Event(EVENT));
}

/** 조회 기록 — 같은 심볼은 맨 앞으로 이동, 최대 MAX_ENTRIES 유지. 이름 없이 재기록되면 기존 이름 보존. */
export function addViewedSymbol(symbol: string, name?: string) {
  const upper = symbol.toUpperCase();
  const current = getViewedSymbols();
  const prev = current.find((e) => e.symbol === upper);
  // 이미 맨 앞이고 바뀔 게 없으면 불필요한 쓰기·리렌더를 피한다.
  if (current[0]?.symbol === upper && (name === undefined || name === prev?.name)) return;
  const rest = current.filter((e) => e.symbol !== upper);
  commit([{ symbol: upper, name: name ?? prev?.name }, ...rest].slice(0, MAX_ENTRIES));
}

/** 이력 순서는 그대로 두고 이름만 채운다(이름 조회 결과 반영용). */
export function setViewedSymbolNames(names: Record<string, string>) {
  const current = getViewedSymbols();
  let changed = false;
  const next = current.map((e) => {
    const name = names[e.symbol];
    if (name && name !== e.name) {
      changed = true;
      return { ...e, name };
    }
    return e;
  });
  if (changed) commit(next);
}

export function removeViewedSymbol(symbol: string) {
  const upper = symbol.toUpperCase();
  commit(getViewedSymbols().filter((e) => e.symbol !== upper));
}

export function clearViewedSymbols() {
  commit([]);
}

export function subscribeViewedSymbols(callback: () => void) {
  window.addEventListener(EVENT, callback);
  return () => window.removeEventListener(EVENT, callback);
}
