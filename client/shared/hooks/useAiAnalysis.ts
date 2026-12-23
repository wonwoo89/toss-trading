import { useCallback, useEffect, useState } from 'react';
import { api } from '../api/client';
import type { AiAnalysisState } from '../lib/aiAnalysis';
import { unwrapResult } from '../lib/parse';

const POLL_MS = 3000;

interface Tracked {
  symbol: string;
  state: AiAnalysisState | null;
}

/**
 * 종목별 AI 분석 상태. 마운트·종목 전환 시 마지막 결과를 한 번 조회하고,
 * 실행 중(running)인 동안에만 3초마다 상태를 확인한다. 분석은 서버(claude -p)에서 진행된다.
 * 상태에 종목을 함께 저장해, 종목이 바뀐 직후 이전 종목의 결과가 잠깐 보이지 않게 한다.
 */
export function useAiAnalysis(symbol: string | undefined) {
  const [tracked, setTracked] = useState<Tracked | null>(null);
  const [requestError, setRequestError] = useState<{ symbol: string; message: string } | null>(null);

  const state = tracked && tracked.symbol === symbol ? tracked.state : null;
  const running = state?.status === 'running';

  const fetchState = useCallback(async (target: string, isCancelled: () => boolean) => {
    try {
      const body = unwrapResult(await api.getAiAnalysis(target));
      if (!isCancelled()) setTracked({ symbol: target, state: body });
    } catch {
      // 상태 조회 실패는 다음 주기에 재시도한다.
    }
  }, []);

  useEffect(() => {
    if (!symbol) return;
    let cancelled = false;
    void fetchState(symbol, () => cancelled);
    return () => {
      cancelled = true;
    };
  }, [symbol, fetchState]);

  useEffect(() => {
    if (!symbol || !running) return;
    let cancelled = false;
    const timer = setInterval(() => void fetchState(symbol, () => cancelled), POLL_MS);
    return () => {
      cancelled = true;
      clearInterval(timer);
    };
  }, [symbol, running, fetchState]);

  const start = useCallback(
    async (name: string | undefined, snapshot: unknown) => {
      if (!symbol) return;
      setRequestError(null);
      try {
        const body = unwrapResult(await api.startAiAnalysis(symbol, name, snapshot));
        setTracked({ symbol, state: body });
      } catch (error) {
        setRequestError({
          symbol,
          message: error instanceof Error ? error.message : 'AI 분석을 시작하지 못했습니다.',
        });
      }
    },
    [symbol]
  );

  return {
    state,
    running,
    requestError: requestError && requestError.symbol === symbol ? requestError.message : null,
    start,
  };
}
