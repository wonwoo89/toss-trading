import { useCallback } from 'react';
import { api } from '../api/client';
import { unwrapResult } from '../lib/parse';
import type { TradeHaltRaw } from '../types';
import { usePolling } from './usePolling';

/** 서버가 20초 캐시하는 Nasdaq 피드 — 클라이언트도 같은 주기로만 확인한다(피드 자체는 분당 1회 갱신). */
const TRADE_HALT_POLL_MS = 20_000;

/** 현재 종목의 Nasdaq 거래정지 정보(없으면 undefined). 외부 피드 실패는 조용히 무시한다. */
export function useTradeHalt(symbol: string | undefined): TradeHaltRaw | undefined {
  const fetcher = useCallback(async () => unwrapResult(await api.getTradeHalts()), []);
  const { data } = usePolling<TradeHaltRaw[]>({
    fetcher,
    intervalMs: TRADE_HALT_POLL_MS,
    enabled: Boolean(symbol),
  });
  if (!symbol || !data) return undefined;
  const upper = symbol.toUpperCase();
  return data.find((h) => h.symbol === upper);
}
