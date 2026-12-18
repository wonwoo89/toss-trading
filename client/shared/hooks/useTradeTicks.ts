import { useEffect, useRef } from 'react';

/** 실시간 체결 한 건(토스 WebSocket trade:us). 값은 모두 숫자로 변환된 상태. */
export interface TradeTick {
  price: number;
  quantity: number;
  /** ISO 체결 시각 */
  timestamp: string;
}

/** 화면 갱신은 이 주기로 모아서 한 번에 — 체결이 초당 수십 건인 종목에서도 렌더가 폭주하지 않게. */
const FLUSH_MS = 100;

/**
 * BFF 의 실시간 체결 SSE(/api/stream/trades/:symbol) 구독. 토스 WebSocket 을 서버가 중계한다.
 *  - 체결은 FLUSH_MS 동안 모아 `onTicks`(오래된 것 → 최신 순)로 한 번에 전달한다.
 *  - 체결 프레임은 유실될 수 있고 연결이 끊기면 그 구간은 재전달되지 않는다 → 재연결/서버 resync 때
 *    `onResync` 로 알려 호출 측이 REST 로 보정하게 한다.
 */
export function useTradeTicks(
  symbol: string | null | undefined,
  onTicks: (ticks: TradeTick[]) => void,
  onResync: () => void
) {
  const onTicksRef = useRef(onTicks);
  const onResyncRef = useRef(onResync);
  onTicksRef.current = onTicks;
  onResyncRef.current = onResync;

  useEffect(() => {
    if (!symbol || typeof EventSource === 'undefined') return;

    const source = new EventSource(`/api/stream/trades/${encodeURIComponent(symbol)}`);
    let buffer: TradeTick[] = [];
    let timer: ReturnType<typeof setTimeout> | undefined;
    let opened = false;

    const flush = () => {
      timer = undefined;
      if (buffer.length === 0) return;
      const ticks = buffer;
      buffer = [];
      onTicksRef.current(ticks);
    };

    source.addEventListener('open', () => {
      if (opened) onResyncRef.current(); // 최초 연결은 초기 로딩이 이미 최신
      opened = true;
    });
    source.addEventListener('resync', () => onResyncRef.current());
    source.addEventListener('trade', (event) => {
      try {
        const raw = JSON.parse((event as MessageEvent<string>).data) as {
          price?: string;
          volume?: string;
          timestamp?: string;
        };
        const price = Number(raw.price);
        const quantity = Number(raw.volume);
        if (!(price > 0) || !Number.isFinite(quantity) || !raw.timestamp) return;
        buffer.push({ price, quantity, timestamp: raw.timestamp });
        if (timer === undefined) timer = setTimeout(flush, FLUSH_MS);
      } catch {
        // 잘못된 프레임은 무시 — 다음 REST 폴링이 보정한다.
      }
    });

    return () => {
      clearTimeout(timer);
      source.close();
    };
  }, [symbol]);
}
