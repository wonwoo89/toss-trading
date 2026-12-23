import type { ChartCandle } from '../types';

/**
 * 판단 근거 패널용 객관 지표 — 일봉 캔들에서 계산하는 순수 함수 모음.
 * 매수·매도 신호나 점수는 만들지 않고, 정의가 분명한 값만 계산한다(정의는 EVIDENCE_NOTES 참고).
 * 필요한 기간보다 데이터가 적으면(신규 상장 등) 해당 지표는 undefined 로 둔다.
 */

export const RETURN_PERIODS = [1, 5, 20, 60, 120] as const;
export const MA_PERIODS = [5, 20, 60, 120] as const;
const RANGE_WINDOW_MAX = 250; // 약 1년(거래일). 데이터가 짧으면 가용한 만큼만 쓴다.
const RSI_PERIOD = 14;
const ATR_PERIOD = 14;
const BOLLINGER_PERIOD = 20;
const BOLLINGER_K = 2;
const VOLATILITY_PERIOD = 20;
const VOLUME_AVG_PERIOD = 20;

export interface EvidenceMetrics {
  /** 계산에 쓴 일봉 수. */
  sampleDays: number;
  /** 마지막(현재) 종가. */
  close: number;
  /** 기간별 수익률(소수). 키는 거래일 수. */
  returns: Partial<Record<(typeof RETURN_PERIODS)[number], number>>;
  range?: {
    windowDays: number;
    high: number;
    low: number;
    /** (종가-저가)/(고가-저가), 0~1. */
    position: number;
    /** 고점 대비(≤0). */
    fromHigh: number;
    /** 저점 대비(≥0). */
    fromLow: number;
  };
  /** 이동평균 값과 현재가의 이격률(소수). */
  movingAverages: Partial<Record<(typeof MA_PERIODS)[number], { value: number; deviation: number }>>;
  rsi14?: number;
  bollinger?: { upper: number; mid: number; lower: number; percentB?: number; bandwidth: number };
  /** ATR(14)/종가. */
  atrPercent?: number;
  /** 최근 20일 일간 수익률의 표본 표준편차(소수). */
  dailyStdDev?: number;
  /** 최근 20일 중 일간 등락 절대값 최대(소수, 부호 유지). */
  maxDailyMove?: number;
  /** 당일 일중 변동폭 (고가-저가)/전일 종가. */
  intradayRange?: number;
  /** 당일 갭 시가/전일 종가-1. */
  gap?: number;
  /** 당일(진행 중이면 누적) 거래량 / 직전 20일 평균 거래량. 장 초반에는 낮게 나온다. */
  volumeRatio?: number;
  /** 직전 마감 거래일 거래량 / 그 이전 20일 평균 거래량. */
  prevVolumeRatio?: number;
  /** 연속 상승(+)/하락(-) 일수. */
  streak: number;
}

function sma(values: number[], period: number): number | undefined {
  if (values.length < period) return undefined;
  const slice = values.slice(-period);
  return slice.reduce((a, b) => a + b, 0) / period;
}

function stdDev(values: number[], sample: boolean): number {
  const mean = values.reduce((a, b) => a + b, 0) / values.length;
  const variance =
    values.reduce((a, b) => a + (b - mean) ** 2, 0) / (sample ? values.length - 1 : values.length);
  return Math.sqrt(variance);
}

/** Wilder RSI. 종가 period+1 개 이상 필요. 손실이 0이면 100. */
function rsi(closes: number[], period: number): number | undefined {
  if (closes.length < period + 1) return undefined;
  let gain = 0;
  let loss = 0;
  for (let i = 1; i <= period; i += 1) {
    const diff = closes[i] - closes[i - 1];
    if (diff >= 0) gain += diff;
    else loss -= diff;
  }
  let avgGain = gain / period;
  let avgLoss = loss / period;
  for (let i = period + 1; i < closes.length; i += 1) {
    const diff = closes[i] - closes[i - 1];
    avgGain = (avgGain * (period - 1) + Math.max(diff, 0)) / period;
    avgLoss = (avgLoss * (period - 1) + Math.max(-diff, 0)) / period;
  }
  if (avgLoss === 0) return avgGain === 0 ? 50 : 100;
  return 100 - 100 / (1 + avgGain / avgLoss);
}

/** Wilder ATR. 캔들 period+1 개 이상 필요. */
function atr(candles: ChartCandle[], period: number): number | undefined {
  if (candles.length < period + 1) return undefined;
  const trueRange = (i: number) => {
    const c = candles[i];
    const prevClose = candles[i - 1].close;
    return Math.max(c.high - c.low, Math.abs(c.high - prevClose), Math.abs(c.low - prevClose));
  };
  let value = 0;
  for (let i = 1; i <= period; i += 1) value += trueRange(i);
  value /= period;
  for (let i = period + 1; i < candles.length; i += 1) {
    value = (value * (period - 1) + trueRange(i)) / period;
  }
  return value;
}

/**
 * 일봉으로 객관 지표를 계산한다. candles 는 순서 무관(내부에서 시간 오름차순 정렬).
 * livePrice 가 있으면 마지막 캔들의 종가(와 고저)를 현재가로 반영한다.
 */
export function computeEvidenceMetrics(
  candles: ChartCandle[],
  livePrice?: number
): EvidenceMetrics | undefined {
  const sorted = candles
    .filter((c) => c.close > 0 && c.high > 0 && c.low > 0)
    .sort((a, b) => a.time - b.time)
    .map((c) => ({ ...c }));
  if (sorted.length === 0) return undefined;

  if (livePrice !== undefined && livePrice > 0) {
    const last = sorted[sorted.length - 1];
    last.close = livePrice;
    last.high = Math.max(last.high, livePrice);
    last.low = Math.min(last.low, livePrice);
  }

  const n = sorted.length;
  const closes = sorted.map((c) => c.close);
  const close = closes[n - 1];
  const last = sorted[n - 1];

  const returns: EvidenceMetrics['returns'] = {};
  for (const period of RETURN_PERIODS) {
    if (n > period) returns[period] = close / closes[n - 1 - period] - 1;
  }

  const windowCandles = sorted.slice(-RANGE_WINDOW_MAX);
  const high = Math.max(...windowCandles.map((c) => c.high));
  const low = Math.min(...windowCandles.map((c) => c.low));
  const range =
    n >= 2
      ? {
          windowDays: windowCandles.length,
          high,
          low,
          position: high > low ? (close - low) / (high - low) : 0.5,
          fromHigh: close / high - 1,
          fromLow: close / low - 1,
        }
      : undefined;

  const movingAverages: EvidenceMetrics['movingAverages'] = {};
  for (const period of MA_PERIODS) {
    const value = sma(closes, period);
    if (value !== undefined) movingAverages[period] = { value, deviation: close / value - 1 };
  }

  let bollinger: EvidenceMetrics['bollinger'];
  if (n >= BOLLINGER_PERIOD) {
    const window = closes.slice(-BOLLINGER_PERIOD);
    const mid = window.reduce((a, b) => a + b, 0) / BOLLINGER_PERIOD;
    const sd = stdDev(window, false); // 모집단 표준편차(통상의 볼린저 정의)
    const upper = mid + BOLLINGER_K * sd;
    const lower = mid - BOLLINGER_K * sd;
    bollinger = {
      upper,
      mid,
      lower,
      percentB: upper > lower ? (close - lower) / (upper - lower) : undefined,
      bandwidth: mid > 0 ? (upper - lower) / mid : 0,
    };
  }

  const atrValue = atr(sorted, ATR_PERIOD);

  let dailyStdDev: number | undefined;
  let maxDailyMove: number | undefined;
  if (n > VOLATILITY_PERIOD) {
    const daily: number[] = [];
    for (let i = n - VOLATILITY_PERIOD; i < n; i += 1) daily.push(closes[i] / closes[i - 1] - 1);
    dailyStdDev = stdDev(daily, true);
    maxDailyMove = daily.reduce((m, v) => (Math.abs(v) > Math.abs(m) ? v : m), 0);
  }

  const prevClose = n >= 2 ? closes[n - 2] : undefined;
  const intradayRange = prevClose ? (last.high - last.low) / prevClose : undefined;
  const gap = prevClose ? last.open / prevClose - 1 : undefined;

  // endExclusive 번째 캔들 직전 20거래일 평균 대비 해당 캔들의 거래량 배수.
  const volumeRatioAt = (index: number): number | undefined => {
    if (index < VOLUME_AVG_PERIOD) return undefined;
    const prior = sorted.slice(index - VOLUME_AVG_PERIOD, index).map((c) => c.volume);
    const avg = prior.reduce((a, b) => a + b, 0) / prior.length;
    return avg > 0 ? sorted[index].volume / avg : undefined;
  };
  const volumeRatio = volumeRatioAt(n - 1);
  const prevVolumeRatio = volumeRatioAt(n - 2);

  let streak = 0;
  for (let i = n - 1; i >= 1; i -= 1) {
    const diff = closes[i] - closes[i - 1];
    if (diff === 0) break;
    const dir = diff > 0 ? 1 : -1;
    if (streak === 0 || Math.sign(streak) === dir) streak += dir;
    else break;
  }

  return {
    sampleDays: n,
    close,
    returns,
    range,
    movingAverages,
    rsi14: rsi(closes, RSI_PERIOD),
    bollinger,
    atrPercent: atrValue !== undefined ? atrValue / close : undefined,
    dailyStdDev,
    maxDailyMove,
    intradayRange,
    gap,
    volumeRatio,
    prevVolumeRatio,
    streak,
  };
}

/** 지표 정의(툴팁용) — 해석·신호가 아니라 계산식만 적는다. */
export const EVIDENCE_NOTES = {
  returns: '종가 기준 N 거래일 전 대비 변화율',
  range: '가용 일봉(최대 250일)의 고가·저가. 위치 = (현재가-저가)/(고가-저가)',
  ma: '종가 단순이동평균. 이격 = 현재가/이평-1',
  rsi: 'Wilder RSI(14). 0~100, 통상 70↑·30↓를 과열·침체 구간 기준으로 참고',
  bollinger: '20일 이평 ±2σ(모집단). %B = (현재가-하단)/(상단-하단), 밴드폭 = (상단-하단)/중심선',
  atr: 'Wilder ATR(14)/현재가 — 하루 평균 변동 폭',
  stdDev: '최근 20일 일간 수익률의 표본 표준편차',
  maxMove: '최근 20일 중 일간 등락 절대값이 가장 큰 날',
  intraday: '당일 (고가-저가)/전일 종가',
  gap: '당일 시가/전일 종가-1',
  volume:
    '거래량 / 직전 20거래일 평균 거래량. 당일은 장 진행 중 누적이라 장 초반에는 낮게 나오고, 직전 거래일은 마감 기준',
  streak: '연속 상승(+)·하락(-) 거래일',
} as const;
