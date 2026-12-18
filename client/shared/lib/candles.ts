import { toNumber } from './parse';
import type { TradeTick } from '../hooks/useMarketStream';
import type { CandleInterval, CandleRaw, ChartCandle } from '../types';

export function getCandleCount(interval: CandleInterval) {
  if (interval === '1M') return 24;
  if (interval === '1w') return 52;
  // 15/30분봉은 서버가 토스 1분봉을 모아 만든다(봉당 15·30콜) — 소스 호출량을 줄이기 위해 봉 수 축소.
  if (interval === '30m') return 60;
  if (interval === '15m') return 90;
  return 120;
}

export function getHistoryCandleCount(interval: CandleInterval) {
  if (interval === '30m') return 60;
  if (interval === '15m') return 90;
  return 200;
}

export function mergeChartCandles(...groups: ChartCandle[][]): ChartCandle[] {
  const byTime = new Map<number, ChartCandle>();

  for (const group of groups) {
    for (const candle of group) {
      byTime.set(candle.time, candle);
    }
  }

  return [...byTime.values()].sort((a, b) => a.time - b.time);
}

// 종목+인터벌별 최근 캔들 캐시. 종목 전환 시 마지막으로 본 차트를 즉시 보여줘
// "변경 딜레이(빈 차트)"를 없앤다. 메모리만 사용(세션 한정), 최근 N개만 유지.
const candleCache = new Map<string, ChartCandle[]>();
const CANDLE_CACHE_LIMIT = 30;

export function getCachedCandles(key: string): ChartCandle[] | undefined {
  return candleCache.get(key);
}

export function setCachedCandles(key: string, candles: ChartCandle[]): void {
  // 재삽입으로 LRU 순서 유지
  candleCache.delete(key);
  candleCache.set(key, candles);
  if (candleCache.size > CANDLE_CACHE_LIMIT) {
    const oldest = candleCache.keys().next().value;
    if (oldest !== undefined) candleCache.delete(oldest);
  }
}

export function mapApiCandles(candles: CandleRaw[]): ChartCandle[] {
  return candles
    .map((candle) => ({
      time: Math.floor(new Date(candle.timestamp).getTime() / 1000),
      open: toNumber(candle.openPrice) ?? 0,
      high: toNumber(candle.highPrice) ?? 0,
      low: toNumber(candle.lowPrice) ?? 0,
      close: toNumber(candle.closePrice) ?? 0,
      volume: toNumber(candle.volume) ?? 0,
    }))
    .filter((candle) => candle.open > 0 && candle.close > 0);
}

/** 인터벌 길이(초). 주/월봉은 경계가 달력 기준이라 null(틱 반영 안 함). */
function candleIntervalSeconds(interval: string): number | null {
  const minutes = interval.match(/^(\d+)m$/);
  if (minutes) return Number(minutes[1]) * 60;
  if (interval === '1d') return 86_400;
  return null;
}

/**
 * 실시간 체결을 마지막 캔들에 반영한다(고가/저가/종가/거래량). 분봉은 체결이 마지막 캔들의 구간을
 * 넘어서면 새 캔들을 만든다(구간 경계는 마지막 캔들 시각에서 인터벌 배수로 정렬).
 *
 * 체결 프레임은 유실될 수 있으므로 이 값은 REST 캔들이 다음에 도착할 때까지의 '임시' 값이다 —
 * mergeChartCandles 가 같은 시각의 REST 캔들로 덮어써 거래량·고저가를 바로잡는다.
 * 과거 캔들(마지막보다 이전 시각 체결)과 주/월봉은 건드리지 않는다.
 */
export function applyTicksToCandles(
  prev: ChartCandle[],
  ticks: TradeTick[],
  interval: string
): ChartCandle[] {
  const intervalSec = candleIntervalSeconds(interval);
  if (!intervalSec || prev.length === 0 || ticks.length === 0) return prev;

  const sorted = [...ticks].sort((a, b) => Date.parse(a.timestamp) - Date.parse(b.timestamp));
  const next = prev.slice();
  let changed = false;

  for (const tick of sorted) {
    const t = Math.floor(Date.parse(tick.timestamp) / 1000);
    if (!Number.isFinite(t)) continue;
    const last = next[next.length - 1];
    if (t < last.time) continue;

    if (t < last.time + intervalSec) {
      next[next.length - 1] = {
        ...last,
        high: Math.max(last.high, tick.price),
        low: Math.min(last.low, tick.price),
        close: tick.price,
        volume: last.volume + tick.quantity,
      };
      changed = true;
    } else if (interval !== '1d') {
      const bucket = last.time + Math.floor((t - last.time) / intervalSec) * intervalSec;
      next.push({
        time: bucket,
        open: tick.price,
        high: tick.price,
        low: tick.price,
        close: tick.price,
        volume: tick.quantity,
      });
      changed = true;
    }
  }

  return changed ? next : prev;
}
