import type { TradeHaltRaw } from '../types';

/** Nasdaq 거래정지 사유 코드 → 한글 설명. 모르는 코드는 코드 그대로 보여준다. */
export const HALT_REASON_LABELS: Record<string, string> = {
  T1: '뉴스 대기',
  T2: '뉴스 공개',
  T3: '뉴스·재개 시각 공지',
  T5: '단일종목 거래정지',
  T6: '비정상 시장활동',
  T7: '단일종목 정지·추가정보',
  T8: 'ETF 거래정지',
  T12: '추가정보 요청',
  H4: '상장기준 미충족',
  H9: '공시 미제출',
  H10: 'SEC 거래정지',
  H11: '규제 사유',
  O1: '운영상 정지',
  IPO1: 'IPO 미개시',
  M1: '기업행위',
  M2: '호가 불가',
  LUDP: '변동성 정지(LULD)',
  LUDS: '변동성 정지(스트래들)',
  MWC1: '시장 서킷브레이커 1단계',
  MWC2: '시장 서킷브레이커 2단계',
  MWC3: '시장 서킷브레이커 3단계',
  MWC0: '서킷브레이커 이월',
  R4: '자격 충족(재개)',
  R9: '필터 충족(재개)',
  C3: '발행사 뉴스 종료',
  C4: '발행사 뉴스 종료(재개 대기)',
  C9: '필터 충족(재개 대기)',
  C11: '거래 재개 예정',
};

/** LULD 변동성 정지는 5분이 기본이고, 재개 호가가 안 모이면 5분씩 연장된다. */
const LULD_STEP_MS = 5 * 60 * 1000;
const DAY_MS = 24 * 60 * 60 * 1000;

export function isHaltActive(halt: TradeHaltRaw): boolean {
  return halt.resumptionTradeAt === null;
}

function isLuld(halt: TradeHaltRaw): boolean {
  return halt.reasonCode === 'LUDP' || halt.reasonCode === 'LUDS';
}

/** 지금 보여줄 가치가 있는 정지인지 — 정지 중이거나, 최근 24시간 안에 정지된 종목. */
export function shouldShowHalt(
  halt: TradeHaltRaw | undefined,
  nowMs: number
): halt is TradeHaltRaw {
  if (!halt) return false;
  if (isHaltActive(halt)) return true;
  return halt.haltedAt !== null && nowMs - halt.haltedAt < DAY_MS;
}

const kstFormatter = new Intl.DateTimeFormat('ko-KR', {
  timeZone: 'Asia/Seoul',
  month: '2-digit',
  day: '2-digit',
  hour: '2-digit',
  minute: '2-digit',
  second: '2-digit',
  hourCycle: 'h23',
});

function formatKst(ms: number): string {
  const parts = Object.fromEntries(
    kstFormatter.formatToParts(new Date(ms)).map((p) => [p.type, p.value])
  );
  return `${parts.month}.${parts.day} ${parts.hour}:${parts.minute}:${parts.second} KST`;
}

function formatRemaining(targetMs: number, nowMs: number): string {
  const sec = Math.ceil((targetMs - nowMs) / 1000);
  if (sec <= 0) return ' · 재개 대기';
  return ` · 남은 ${Math.floor(sec / 60)}:${String(sec % 60).padStart(2, '0')}`;
}

export interface HaltSummary {
  /** '정지 중' | '재개됨' */
  status: string;
  active: boolean;
  detail: string;
}

export function describeHalt(halt: TradeHaltRaw, nowMs: number): HaltSummary {
  const active = isHaltActive(halt);
  const parts = [`${HALT_REASON_LABELS[halt.reasonCode] ?? halt.reasonCode} (${halt.reasonCode})`];
  if (halt.haltedAt !== null) parts.push(`정지 ${formatKst(halt.haltedAt)}`);

  if (active) {
    if (
      halt.resumptionQuoteAt !== null &&
      halt.resumptionQuoteAt > (halt.haltedAt ?? Number.NEGATIVE_INFINITY)
    ) {
      parts.push(
        `재개 예정 ${formatKst(halt.resumptionQuoteAt)}${formatRemaining(halt.resumptionQuoteAt, nowMs)}`
      );
    } else if (isLuld(halt) && halt.haltedAt !== null) {
      // 피드는 정지 직후 재개 시각을 비워 둔다 — 5분 단위로 추정.
      let resume = halt.haltedAt + LULD_STEP_MS;
      while (resume < nowMs) resume += LULD_STEP_MS;
      parts.push(
        `재개 예상 ~${formatKst(resume)}${formatRemaining(resume, nowMs)} (5분 단위 연장 가능)`
      );
    } else {
      parts.push('재개 시각 미정');
    }
  } else if (halt.resumptionTradeAt !== null) {
    parts.push(`재개 ${formatKst(halt.resumptionTradeAt)}`);
  }
  parts.push('Nasdaq');

  return { status: active ? '정지 중' : '재개됨', active, detail: parts.join(' · ') };
}
