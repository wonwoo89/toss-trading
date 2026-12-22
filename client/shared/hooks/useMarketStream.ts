import { useEffect, useRef } from 'react';

/** 실시간 체결 한 건(토스 WebSocket trade:us). 값은 모두 숫자로 변환된 상태. */
export interface TradeTick {
  price: number;
  quantity: number;
  /** ISO 체결 시각 */
  timestamp: string;
}

/** 실시간 호가 스냅샷(전체 상태). 단계 수는 REST 호가 조회와 같다. */
export interface OrderbookSnapshot {
  bids: { price: number; quantity: number }[];
  asks: { price: number; quantity: number }[];
  currency?: string;
}

/** 화면 갱신은 이 주기로 모아서 한 번에 — 체결이 초당 수십 건인 종목에서도 렌더가 폭주하지 않게. */
const FLUSH_MS = 100;

/**
 * BFF 의 실시간 시세 SSE(/api/stream/market/:symbol) 구독 — 체결 + 호가. 토스 WebSocket 을 서버가 중계한다.
 * (브라우저 동시 연결 수를 아끼려고 한 연결로 합쳤다)
 *  - 체결은 FLUSH_MS 동안 모아 `onTicks`(오래된 것 → 최신 순)로 한 번에 전달한다.
 *  - 호가는 매번 전체 스냅샷이라 FLUSH_MS 안에서는 마지막 것만 `onOrderbook` 으로 전달한다.
 *  - 프레임은 유실될 수 있고 연결이 끊기면 그 구간은 재전달되지 않는다 → 재연결/서버 resync 때
 *    `onResync` 로 알려 호출 측이 REST 로 보정하게 한다.
 */
export function useMarketStream(
  symbol: string | null | undefined,
  handlers: {
    onTicks: (ticks: TradeTick[]) => void;
    onOrderbook: (book: OrderbookSnapshot) => void;
    onResync: () => void;
  }
) {
  const handlersRef = useRef(handlers);
  handlersRef.current = handlers;

  useEffect(() => {
    if (!symbol || typeof EventSource === 'undefined') return;

    const source = new EventSource(`/api/stream/market/${encodeURIComponent(symbol)}`);
    let buffer: TradeTick[] = [];
    let latestBook: OrderbookSnapshot | null = null;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let opened = false;

    const flush = () => {
      timer = undefined;
      if (buffer.length > 0) {
        const ticks = buffer;
        buffer = [];
        handlersRef.current.onTicks(ticks);
      }
      if (latestBook) {
        const book = latestBook;
        latestBook = null;
        handlersRef.current.onOrderbook(book);
      }
    };

    source.addEventListener('open', () => {
      if (opened) handlersRef.current.onResync(); // 최초 연결은 초기 로딩이 이미 최신
      opened = true;
    });
    source.addEventListener('resync', () => handlersRef.current.onResync());
    source.addEventListener('orderbook', (event) => {
      try {
        const raw = JSON.parse((event as MessageEvent<string>).data) as {
          currency?: string;
          bids?: { price: string; volume: string }[];
          asks?: { price: string; volume: string }[];
        };
        const toLevels = (levels?: { price: string; volume: string }[]) =>
          (levels ?? []).map((l) => ({ price: Number(l.price), quantity: Number(l.volume) }));
        latestBook = { bids: toLevels(raw.bids), asks: toLevels(raw.asks), currency: raw.currency };
        if (timer === undefined) timer = setTimeout(flush, FLUSH_MS);
      } catch {
        // 잘못된 프레임은 무시 — 다음 REST 폴링이 보정한다.
      }
    });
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
