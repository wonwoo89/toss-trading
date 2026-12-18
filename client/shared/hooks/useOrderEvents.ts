import { useEffect, useRef } from 'react';

export interface OrderStreamMessage {
  /** 'order': 주문 이벤트(접수·체결·취소…), 'resync': 연결이 끊겼다 복구돼 상태를 다시 맞춰야 함 */
  kind: 'order' | 'resync';
  /** 주문 이벤트 종류(PENDING / PARTIAL_FILL / FILL / CANCELED …). kind='order' 일 때만. */
  event?: string;
  symbol?: string;
}

/**
 * BFF 의 주문 이벤트 SSE(/api/stream/orders) 구독. 토스 WebSocket(personal:order)을 서버가 중계한다.
 * EventSource 는 끊기면 자동 재연결하므로, 재연결(open)마다 'resync' 를 내려 놓친 이벤트를 REST 로 보정하게 한다.
 */
export function useOrderEvents(
  accountSeq: string | null | undefined,
  onMessage: (message: OrderStreamMessage) => void
) {
  const handlerRef = useRef(onMessage);
  handlerRef.current = onMessage;

  useEffect(() => {
    if (!accountSeq || typeof EventSource === 'undefined') return;

    const source = new EventSource(
      `/api/stream/orders?accountSeq=${encodeURIComponent(accountSeq)}`
    );
    let opened = false;

    source.addEventListener('open', () => {
      // 최초 연결은 초기 로딩이 이미 최신이므로 건너뛰고, 재연결일 때만 보정한다.
      if (opened) handlerRef.current({ kind: 'resync' });
      opened = true;
    });

    source.addEventListener('resync', () => handlerRef.current({ kind: 'resync' }));

    source.addEventListener('order', (event) => {
      try {
        const payload = JSON.parse((event as MessageEvent<string>).data) as {
          event?: string;
          order?: { symbol?: string };
        };
        handlerRef.current({ kind: 'order', event: payload.event, symbol: payload.order?.symbol });
      } catch {
        handlerRef.current({ kind: 'resync' });
      }
    });

    return () => source.close();
  }, [accountSeq]);
}
