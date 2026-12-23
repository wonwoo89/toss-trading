import { floorToTick as floorToUsTick, tickSizeFor as usTickSize } from './usTick';

/**
 * 국내(KRX) 주식 호가단위 — 2023-01 개편 기준 가격대별 표.
 *  ETF/ETN 은 2,000원 이상 구간이 5원 단위인데, 아래 표로 내림한 가격은 5원의 배수라 ETF 에도 유효하다.
 *  (스테퍼는 ETF 에서 한 칸이 더 클 수 있음 — 잘못된 호가는 서버가 올바른 단위와 함께 거절한다.)
 */
const KR_TICK_TABLE: ReadonlyArray<readonly [upTo: number, tick: number]> = [
  [2_000, 1],
  [5_000, 5],
  [20_000, 10],
  [50_000, 50],
  [200_000, 100],
  [500_000, 500],
  [Infinity, 1_000],
];

export function krTickSize(price: number) {
  for (const [upTo, tick] of KR_TICK_TABLE) {
    if (price < upTo) return tick;
  }
  return 1_000;
}

/** 원화 지정가를 해당 가격대의 호가단위로 내림한다. */
export function floorToKrTick(value: number | undefined) {
  if (value === undefined || !Number.isFinite(value)) return value;
  const tick = krTickSize(value);
  return Math.floor(value / tick) * tick;
}

/** 원화 가격을 해당 가격대의 호가단위로 올림한다(목표가가 목표 수익에 미달하지 않도록). */
export function ceilToKrTick(value: number) {
  const tick = krTickSize(value);
  return Math.ceil(value / tick - 1e-9) * tick;
}

/** 통화에 맞는 호가단위(KRW=국내 표, 그 외=미국). */
export function tickSizeForCurrency(price: number, currency?: string) {
  return currency === 'KRW' ? krTickSize(price) : usTickSize(price);
}

/** 통화에 맞는 호가단위로 지정가를 내림한다. */
export function floorToTickForCurrency(value: number | undefined, currency?: string) {
  return currency === 'KRW' ? floorToKrTick(value) : floorToUsTick(value);
}

/** 1억원 이상 주문은 토스 API 가 `confirmHighValueOrder: true` 를 요구한다. */
export const KR_HIGH_VALUE_ORDER_KRW = 100_000_000;
