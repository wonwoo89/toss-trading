import { Router, type Request, type Response } from 'express';
import { getDefaultAccountSeq } from '../lib/toss-client.js';
import { tossStream, type StreamEvent } from '../lib/toss-stream.js';

export const streamRouter = Router();

const HEARTBEAT_MS = 25_000;

function openSse(
  req: Request,
  res: Response,
  subscribe: (send: (e: StreamEvent) => void) => () => void
) {
  res.set({
    'Content-Type': 'text/event-stream',
    'Cache-Control': 'no-cache, no-transform',
    Connection: 'keep-alive',
    'X-Accel-Buffering': 'no',
  });
  res.flushHeaders();
  res.write('retry: 3000\n\n');

  const unsubscribe = subscribe((event) => {
    res.write(`event: ${event.kind}\ndata: ${JSON.stringify(event.data ?? {})}\n\n`);
  });
  const heartbeat = setInterval(() => res.write(': hb\n\n'), HEARTBEAT_MS);

  req.on('close', () => {
    clearInterval(heartbeat);
    unsubscribe();
  });
}

/**
 * 주문 이벤트 SSE. 토스 WebSocket(personal:order)을 BFF 가 중계한다.
 *  - event: order   → data: { event, accountSeq, order }  (접수/체결/취소/정정…)
 *  - event: resync  → 연결이 끊겼다 복구됨 — REST 로 주문 상태를 다시 맞춰야 한다.
 */
streamRouter.get('/orders', (req, res) => {
  const accountSeq = String(req.query.accountSeq ?? getDefaultAccountSeq() ?? '');
  if (!accountSeq) {
    res.status(400).json({ error: { message: 'accountSeq is required' } });
    return;
  }

  openSse(req, res, (send) => tossStream.subscribeOrders(accountSeq, send));
});

/**
 * 실시간 체결 SSE (미국 종목).
 *  - event: trade   → data: { price, volume, timestamp, currency }
 *  - event: resync  → 연결이 끊겼다 복구됨 — 놓친 체결이 있을 수 있어 REST 로 보정해야 한다.
 */
streamRouter.get('/trades/:symbol', (req, res) => {
  const symbol = req.params.symbol.trim().toUpperCase();
  if (!/^[A-Z0-9.-]{1,12}$/.test(symbol)) {
    res.status(400).json({ error: { message: 'invalid symbol' } });
    return;
  }
  openSse(req, res, (send) => tossStream.subscribeTrades(symbol, send));
});
