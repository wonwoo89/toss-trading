/**
 * 토스 Open API WebSocket 중계 — 주문 이벤트(personal:order) + 실시간 체결(trade:us) + 호가(orderbook:us).
 *
 * 브라우저는 handshake 에 Authorization 헤더를 실을 수 없고 허용 IP 도 서버 기준이라, BFF 가 토스와
 * 연결을 **하나만** 맺고 구독 항목(계좌·종목)을 SSE 클라이언트에 나눠준다.
 * (계정당 동시 연결 2개 제한 → 연결 하나를 모든 브라우저 탭이 공유)
 *
 * 스펙: https://openapi.tossinvest.com/openapi-docs/latest/asyncapi.json
 *  - 구독은 선언형 full-replace: 배열 하나가 현재 구독 전체. 선언은 5회/초 제한 → 디바운스.
 *  - 클라이언트 수신이 180초 없으면 서버가 끊는다 → 60초마다 텍스트 'PING'.
 *  - 끊기면 지수 백오프(1s→2s→4s…)로 재연결 후 다시 선언. 끊긴 구간의 이벤트는 재전달되지 않으므로
 *    재연결 때마다 'resync' 를 내려 클라이언트가 REST 로 상태를 다시 맞추게 한다.
 */
import WebSocket from 'ws';
import { clearTokenCache, getAccessToken } from './auth.js';

const WS_URL = 'wss://openapi-ws.tossinvest.com/ws/v1';
const PING_INTERVAL_MS = 60_000;
const DECLARE_DEBOUNCE_MS = 300;
const IDLE_CLOSE_MS = 30_000;
const MAX_BACKOFF_MS = 30_000;

export type StreamEvent =
  | { kind: 'order'; data: unknown }
  | { kind: 'trade'; data: unknown }
  | { kind: 'orderbook'; data: unknown }
  | { kind: 'resync'; data?: undefined };

type Listener = (event: StreamEvent) => void;

const ORDER_PREFIX = 'personal:order:';
const TRADE_PREFIX = 'trade:us:';
const ORDERBOOK_PREFIX = 'orderbook:us:';
// 연결당 구독 한도(codes 합산). 초과분(가장 나중에 추가된 종목)은 구독하지 않는다.
const MAX_SUBSCRIPTIONS = 100;

class TossStream {
  private ws: WebSocket | null = null;
  private listeners = new Map<string, Set<Listener>>();
  private connecting = false;
  private attempt = 0;
  private pingTimer: ReturnType<typeof setInterval> | undefined;
  private declareTimer: ReturnType<typeof setTimeout> | undefined;
  private reconnectTimer: ReturnType<typeof setTimeout> | undefined;
  private idleTimer: ReturnType<typeof setTimeout> | undefined;

  /** 계좌의 주문 이벤트 구독. */
  subscribeOrders(accountSeq: string, listener: Listener): () => void {
    return this.subscribe(`${ORDER_PREFIX}${accountSeq}`, listener);
  }

  /** 미국 종목 시세 구독 — 실시간 체결 + 호가를 한 리스너로 받는다. */
  subscribeMarket(symbol: string, listener: Listener): () => void {
    const upper = symbol.toUpperCase();
    const offTrade = this.subscribe(`${TRADE_PREFIX}${upper}`, listener);
    const offBook = this.subscribe(`${ORDERBOOK_PREFIX}${upper}`, listener);
    return () => {
      offTrade();
      offBook();
    };
  }

  private subscribe(topic: string, listener: Listener): () => void {
    let set = this.listeners.get(topic);
    const isNewTopic = !set;
    if (!set) {
      set = new Set();
      this.listeners.set(topic, set);
    }
    set.add(listener);
    clearTimeout(this.idleTimer);

    if (!this.ws && !this.connecting && !this.reconnectTimer) void this.connect();
    else if (isNewTopic) this.scheduleDeclare();

    return () => {
      const current = this.listeners.get(topic);
      if (!current) return;
      current.delete(listener);
      if (current.size === 0) {
        this.listeners.delete(topic);
        this.scheduleDeclare();
      }
      if (this.listeners.size === 0) {
        // 탭 새로고침 등으로 잠깐 비는 경우 연결을 유지하다가, 계속 비면 닫는다.
        clearTimeout(this.idleTimer);
        this.idleTimer = setTimeout(() => this.close(), IDLE_CLOSE_MS);
      }
    };
  }

  private async connect() {
    if (this.connecting || this.ws) return;
    this.connecting = true;
    try {
      const token = await getAccessToken();
      if (this.listeners.size === 0) return;

      const ws = new WebSocket(WS_URL, { headers: { Authorization: `Bearer ${token}` } });
      this.ws = ws;

      ws.on('open', () => {
        this.attempt = 0;
        console.log('[toss-stream] connected');
        this.declare();
        clearInterval(this.pingTimer);
        this.pingTimer = setInterval(() => {
          if (ws.readyState === WebSocket.OPEN) ws.send('PING');
        }, PING_INTERVAL_MS);
        // 연결 직후(재연결 포함): 끊겨 있던 동안의 이벤트를 놓쳤을 수 있다.
        this.emitAll({ kind: 'resync' });
      });

      ws.on('message', (raw) => this.handleMessage(raw.toString()));

      ws.on('error', (error) => {
        console.warn(`[toss-stream] error: ${error.message}`);
        // 401(토큰 무효)이면 다음 재연결에서 새 토큰을 받는다.
        if (error.message.includes('401')) clearTokenCache();
      });

      ws.on('close', () => {
        console.log('[toss-stream] closed');
        clearInterval(this.pingTimer);
        if (this.ws === ws) this.ws = null;
        if (this.listeners.size > 0) this.scheduleReconnect();
      });
    } catch (error) {
      console.warn(`[toss-stream] connect failed: ${(error as Error).message}`);
      this.ws = null;
      if (this.listeners.size > 0) this.scheduleReconnect();
    } finally {
      this.connecting = false;
    }
  }

  private scheduleReconnect() {
    if (this.reconnectTimer) return;
    const base = Math.min(1000 * 2 ** this.attempt, MAX_BACKOFF_MS);
    this.attempt += 1;
    const delay = base + Math.random() * 500;
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = undefined;
      void this.connect();
    }, delay);
  }

  private scheduleDeclare() {
    clearTimeout(this.declareTimer);
    this.declareTimer = setTimeout(() => this.declare(), DECLARE_DEBOUNCE_MS);
  }

  private declare() {
    const ws = this.ws;
    if (!ws || ws.readyState !== WebSocket.OPEN) return;
    const topics = [...this.listeners.keys()];
    const accounts = topics
      .filter((t) => t.startsWith(ORDER_PREFIX))
      .map((t) => t.slice(ORDER_PREFIX.length));
    const symbols = topics
      .filter((t) => t.startsWith(TRADE_PREFIX))
      .map((t) => t.slice(TRADE_PREFIX.length));
    const bookSymbols = topics
      .filter((t) => t.startsWith(ORDERBOOK_PREFIX))
      .map((t) => t.slice(ORDERBOOK_PREFIX.length));
    // 체결·호가는 종목당 각각 1건씩 센다. 한도(codes 합산)를 넘으면 종목 단위로 나중 것부터 뺀다.
    const room = Math.max(0, Math.floor((MAX_SUBSCRIPTIONS - accounts.length) / 2));
    if (symbols.length > room) {
      console.warn(
        `[toss-stream] market subscriptions capped at ${room} symbols (requested ${symbols.length})`
      );
    }
    // 배열이 곧 현재 구독 전체(full-replace). 빈 배열이면 전체 해제.
    const declaration: { type: string; codes: string[] }[] = [];
    if (accounts.length > 0) declaration.push({ type: 'personal:order', codes: accounts });
    if (symbols.length > 0) declaration.push({ type: 'trade:us', codes: symbols.slice(0, room) });
    if (bookSymbols.length > 0) {
      declaration.push({ type: 'orderbook:us', codes: bookSymbols.slice(0, room) });
    }
    ws.send(JSON.stringify(declaration));
  }

  private handleMessage(text: string) {
    let frame: {
      type?: string;
      topic?: string;
      data?: unknown;
      error?: { code?: string; message?: string };
      rejected?: unknown[];
    };
    try {
      frame = JSON.parse(text);
    } catch {
      return; // pong 등 JSON 이 아닌 프레임
    }

    if (frame.type === 'message' && frame.topic) {
      const set = this.listeners.get(frame.topic);
      if (!set) return;
      const kind = frame.topic.startsWith(ORDER_PREFIX)
        ? 'order'
        : frame.topic.startsWith(ORDERBOOK_PREFIX)
          ? 'orderbook'
          : 'trade';
      for (const listener of set) listener({ kind, data: frame.data });
      return;
    }

    if (frame.type === 'subscriptions' && Array.isArray(frame.rejected) && frame.rejected.length) {
      console.warn('[toss-stream] subscription rejected:', JSON.stringify(frame.rejected));
      return;
    }

    if (frame.type === 'error') {
      const code = frame.error?.code;
      console.warn(`[toss-stream] server error: ${code} ${frame.error?.message ?? ''}`);
      // 토큰 재검증 실패 → 새 토큰으로 재연결(서버가 곧 연결을 닫는다).
      if (code === 'auth-revoked') clearTokenCache();
    }
  }

  private emitAll(event: StreamEvent) {
    for (const set of this.listeners.values()) for (const listener of set) listener(event);
  }

  close() {
    clearTimeout(this.declareTimer);
    clearTimeout(this.reconnectTimer);
    clearTimeout(this.idleTimer);
    clearInterval(this.pingTimer);
    this.reconnectTimer = undefined;
    const ws = this.ws;
    this.ws = null;
    if (ws) {
      console.log('[toss-stream] closing (no subscribers)');
      ws.removeAllListeners('close');
      ws.on('error', () => {});
      ws.terminate();
    }
  }
}

export const tossStream = new TossStream();

// 서버 종료/재시작(tsx watch 포함) 시 연결을 닫아 '동시 연결 2개' 한도를 낭비하지 않는다.
process.once('exit', () => tossStream.close());
