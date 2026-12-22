import { HOLDINGS_SORT_OPTIONS, type HoldingsSort } from '../../entities/position';

/**
 * 보유 목록 정렬 방식 (localStorage 영속 + 커스텀 이벤트로 컴포넌트 간 동기화).
 * 표시할 때만 적용한다 — 포트폴리오 캐시의 저장 순서(평가금액 순)는 그대로 둔다.
 */
const KEY = 'toss-trading:holdings-sort';
const EVENT = 'toss-trading:holdings-sort-change';
const DEFAULT_SORT: HoldingsSort = 'marketValue';

const VALID = new Set<string>(HOLDINGS_SORT_OPTIONS.map((option) => option.value));

export function getHoldingsSort(): HoldingsSort {
  try {
    const raw = localStorage.getItem(KEY);
    return raw && VALID.has(raw) ? (raw as HoldingsSort) : DEFAULT_SORT;
  } catch {
    return DEFAULT_SORT;
  }
}

export function setHoldingsSort(sort: HoldingsSort) {
  try {
    localStorage.setItem(KEY, sort);
  } catch {
    // ignore storage write errors
  }
  window.dispatchEvent(new Event(EVENT));
}

export function subscribeHoldingsSort(listener: () => void) {
  window.addEventListener(EVENT, listener);
  window.addEventListener('storage', listener);
  return () => {
    window.removeEventListener(EVENT, listener);
    window.removeEventListener('storage', listener);
  };
}
