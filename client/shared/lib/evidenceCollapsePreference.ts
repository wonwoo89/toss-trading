const STORAGE_KEY = 'toss-trading:evidence-collapsed';

/** 판단 근거 패널 접힘 여부 영속 — 차트를 넓게 보려고 접은 상태를 종목 전환·재접속 후에도 유지한다. */
export function getStoredEvidenceCollapsed(): boolean {
  try {
    return localStorage.getItem(STORAGE_KEY) === '1';
  } catch {
    return false;
  }
}

export function setStoredEvidenceCollapsed(collapsed: boolean) {
  try {
    if (collapsed) localStorage.setItem(STORAGE_KEY, '1');
    else localStorage.removeItem(STORAGE_KEY);
  } catch {
    // ignore storage write errors
  }
}
