import type {
  Account,
  ApiEnvelope,
  ApiError,
  BuyingPowerRaw,
  CommissionRaw,
  CandleInterval,
  CandlePageRaw,
  CreateOrderPayload,
  OrderCreateResponse,
  UsMarketCalendarRaw,
  HoldingsItemRaw,
  HoldingsRaw,
  OrderbookRaw,
  OrdersPageRaw,
  PriceInfo,
  SellableQuantityRaw,
  StockInfo,
  StockWarningRaw,
  TradeHaltRaw,
  TradeRaw,
} from '../types';
import type { AiAnalysisState } from '../lib/aiAnalysis';
import type { RawFlows } from '../lib/flows';

const API_BASE = '/api';

export class ApiRequestError extends Error {
  status: number;
  code?: string;
  retryAfterMs?: number;

  constructor(status: number, message: string, code?: string, retryAfterMs?: number) {
    super(message);
    this.name = 'ApiRequestError';
    this.status = status;
    this.code = code;
    this.retryAfterMs = retryAfterMs;
  }

  get isRateLimited() {
    return this.status === 429;
  }
}

function accountHeaders(accountSeq?: string): HeadersInit {
  return accountSeq ? { 'X-Account-Seq': accountSeq } : {};
}

function parseRetryAfterMs(response: Response): number | undefined {
  const raw = response.headers.get('Retry-After');
  if (!raw) return undefined;
  const seconds = Number(raw);
  return Number.isFinite(seconds) && seconds >= 0 ? seconds * 1000 : undefined;
}

/** 요청 타임아웃 — 네트워크 전환/앱 백그라운드로 응답도 실패도 없이 영구 pending 되면
    폴링 체인(완료 → 다음 예약)이 끊긴 채 되살아나지 않아, 상한을 두고 강제로 실패시킨다.
    (BFF 가 토스 429 를 내부 재시도하는 시간까지 감안해 여유 있게 15초) */
const REQUEST_TIMEOUT_MS = 15_000;

async function request<T>(
  path: string,
  options?: RequestInit & { accountSeq?: string }
): Promise<T> {
  const { accountSeq, ...init } = options ?? {};
  const controller = new AbortController();
  const timeoutTimer = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);
  let response: Response;
  try {
    response = await fetch(`${API_BASE}${path}`, {
      ...init,
      signal: init.signal ?? controller.signal,
      headers: {
        'Content-Type': 'application/json',
        ...accountHeaders(accountSeq),
        ...init.headers,
      },
    });
  } catch (error) {
    if (controller.signal.aborted) {
      throw new Error('요청 시간이 초과되었습니다 — 네트워크 상태를 확인해 주세요.', {
        cause: error,
      });
    }
    throw error;
  } finally {
    clearTimeout(timeoutTimer);
  }

  if (!response.ok) {
    // 에러 본문이 JSON 이 아닐 수 있다(프록시 오류·빈 본문 등) → 안전하게 파싱.
    let errorBody: ApiError | undefined;
    try {
      errorBody = (await response.json()) as ApiError;
    } catch {
      errorBody = undefined;
    }

    throw new ApiRequestError(
      response.status,
      errorBody?.error?.message ?? `요청에 실패했습니다 (${response.status})`,
      errorBody?.error?.code,
      parseRetryAfterMs(response)
    );
  }

  if (response.status === 204) {
    return undefined as T;
  }

  return (await response.json()) as T;
}

export const api = {
  getAccounts: () => request<ApiEnvelope<Account[]>>('/account/accounts'),
  // Nasdaq 거래정지 피드(외부 출처, BFF 20초 캐시) — 종목별 최근 정지 1건.
  getTradeHalts: () => request<ApiEnvelope<TradeHaltRaw[]>>('/market/halts'),
  getHoldings: (accountSeq?: string) =>
    request<ApiEnvelope<HoldingsRaw>>('/account/holdings', { accountSeq }),
  getBuyingPower: (accountSeq?: string, currency: 'USD' | 'KRW' = 'USD') =>
    request<ApiEnvelope<BuyingPowerRaw>>(`/account/buying-power?currency=${currency}`, {
      accountSeq,
    }),
  getCommissions: (accountSeq?: string) =>
    request<ApiEnvelope<CommissionRaw[]>>('/account/commissions', { accountSeq }),
  getSellableQuantity: (symbol: string, accountSeq?: string) =>
    request<ApiEnvelope<SellableQuantityRaw>>(`/account/sellable-quantity/${symbol}`, {
      accountSeq,
    }),
  getStock: (symbol: string) => request<ApiEnvelope<StockInfo[]>>(`/market/stocks/${symbol}`),
  searchStocks: (query: string, limit = 12) => {
    const params = new URLSearchParams({ q: query, limit: String(limit) });
    return request<ApiEnvelope<StockInfo[]>>(`/market/stocks/search?${params}`);
  },
  getWarnings: (symbol: string) =>
    request<ApiEnvelope<StockWarningRaw[]>>(`/market/stocks/${symbol}/warnings`),
  getPrice: (symbol: string) => request<ApiEnvelope<PriceInfo[]>>(`/market/prices/${symbol}`),
  getOrderbook: (symbol: string) =>
    request<ApiEnvelope<OrderbookRaw>>(`/market/orderbook/${symbol}`),
  getTrades: (symbol: string) => request<ApiEnvelope<TradeRaw[]>>(`/market/trades/${symbol}`),
  // 국내 종목 수급 묶음(투자자별·프로그램·공매도·신용·대차) — 서버가 5개 호출을 묶어 캐시한다.
  getStockFlows: (symbol: string, count = 40) =>
    request<ApiEnvelope<RawFlows>>(`/market/stocks/${symbol}/flows?count=${count}`),
  // AI 분석(서버의 claude -p) — 시작은 202 로 즉시 응답하고, 진행·결과는 GET 으로 조회한다.
  getAiAnalysis: (symbol: string) =>
    request<ApiEnvelope<AiAnalysisState | null>>(`/ai/analysis/${encodeURIComponent(symbol)}`),
  startAiAnalysis: (symbol: string, name: string | undefined, snapshot: unknown) =>
    request<ApiEnvelope<AiAnalysisState>>(`/ai/analysis/${encodeURIComponent(symbol)}`, {
      method: 'POST',
      body: JSON.stringify({ name, snapshot }),
    }),
  getCandles: (symbol: string, interval: CandleInterval = '1m', count = 120, before?: string) => {
    const params = new URLSearchParams({
      interval,
      count: String(count),
    });
    if (before) {
      params.set('before', before);
    }
    return request<ApiEnvelope<CandlePageRaw>>(`/market/candles/${symbol}?${params}`);
  },
  getMarketSnapshot: (symbol: string) =>
    request<
      ApiEnvelope<{
        price: PriceInfo[];
        orderbook: OrderbookRaw;
        trades: TradeRaw[];
      }>
    >(`/market/snapshot/${symbol}`),
  getUsMarketCalendar: (date?: string) => {
    const params = date ? `?date=${encodeURIComponent(date)}` : '';
    return request<ApiEnvelope<UsMarketCalendarRaw>>(`/market/market-calendar/us${params}`);
  },
  // 국내 장 캘린더 — 서버가 미국 캘린더와 같은 모양(UsMarketCalendarRaw)으로 정규화해 내려준다.
  getKrMarketCalendar: () =>
    request<ApiEnvelope<UsMarketCalendarRaw>>('/market/market-calendar/kr'),
  getPortfolioSnapshot: (accountSeq?: string) =>
    request<
      ApiEnvelope<{
        buyingPower: BuyingPowerRaw;
        holdings: HoldingsRaw;
      }>
    >('/account/snapshot', { accountSeq }),
  getAllOpenOrders: (accountSeq?: string) =>
    request<ApiEnvelope<OrdersPageRaw>>('/orders?status=OPEN', { accountSeq }),
  getTradeSnapshot: (symbol: string, accountSeq?: string) =>
    request<
      ApiEnvelope<{
        orders: OrdersPageRaw;
        sellableQuantity: SellableQuantityRaw | null;
        holding: HoldingsItemRaw | null;
      }>
    >(`/account/snapshot?symbol=${symbol}`, { accountSeq }),
  getOrders: (
    options?: {
      status?: string;
      symbol?: string;
      /** 기간 필터(KST, 주문 생성 시각 기준) — 누적(CLOSED) 내역 조회용. YYYY-MM-DD */
      from?: string;
      to?: string;
      limit?: number;
      cursor?: string;
    },
    accountSeq?: string
  ) => {
    const params = new URLSearchParams();
    if (options?.status) params.set('status', options.status);
    if (options?.symbol) params.set('symbol', options.symbol.toUpperCase());
    if (options?.from) params.set('from', options.from);
    if (options?.to) params.set('to', options.to);
    if (options?.limit) params.set('limit', String(options.limit));
    if (options?.cursor) params.set('cursor', options.cursor);
    const query = params.toString() ? `?${params}` : '';
    return request<ApiEnvelope<OrdersPageRaw>>(`/orders${query}`, { accountSeq });
  },
  getOpenOrders: (symbol: string, accountSeq?: string) =>
    request<ApiEnvelope<OrdersPageRaw>>(`/orders?status=OPEN&symbol=${symbol}`, { accountSeq }),
  createOrder: (payload: CreateOrderPayload, accountSeq?: string) =>
    request<ApiEnvelope<OrderCreateResponse>>('/orders', {
      method: 'POST',
      body: JSON.stringify(payload),
      accountSeq,
    }),
  cancelOrder: (orderId: string, accountSeq?: string) =>
    request(`/orders/${orderId}/cancel`, {
      method: 'POST',
      body: JSON.stringify({}),
      accountSeq,
    }),
};
