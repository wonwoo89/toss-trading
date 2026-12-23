import { Router } from 'express';
import {
  aggregateCandles,
  getRequiredSourceCount,
  getSourceInterval,
  isNativeInterval,
  type SupportedCandleInterval,
} from '../lib/candle-aggregate.js';
import { fetchSourceCandles } from '../lib/fetch-source-candles.js';
import { searchStocks } from '../lib/stock-search.js';
import { tossRequest } from '../lib/toss-client.js';
import { getTradeHalts } from '../lib/trade-halts.js';

export const marketRouter = Router();

marketRouter.get('/stocks/search', async (req, res, next) => {
  try {
    const q = String(req.query.q ?? '').trim();
    if (!q) {
      res.json({ result: [] });
      return;
    }

    const limit = req.query.limit ? Math.min(Number(req.query.limit), 20) : undefined;
    const results = await searchStocks(q, limit);
    res.json({ result: results });
  } catch (error) {
    next(error);
  }
});

// Nasdaq 거래정지 피드(외부 출처) — 종목별 최근 정지 1건. 서버에서 20초 캐시.
marketRouter.get('/halts', async (_req, res, next) => {
  try {
    res.json({ result: await getTradeHalts() });
  } catch (error) {
    next(error);
  }
});

marketRouter.get('/stocks/:symbol', async (req, res, next) => {
  try {
    const data = await tossRequest({
      path: '/api/v1/stocks',
      query: { symbols: req.params.symbol.toUpperCase() },
    });
    res.json(data);
  } catch (error) {
    next(error);
  }
});

marketRouter.get('/stocks/:symbol/warnings', async (req, res, next) => {
  try {
    const data = await tossRequest({
      path: `/api/v1/stocks/${req.params.symbol.toUpperCase()}/warnings`,
    });
    res.json(data);
  } catch (error) {
    next(error);
  }
});

/**
 * 국내 종목 수급 묶음 — 투자자별 매매·프로그램매매·공매도·신용거래·대차거래 일별 기록을 한 번에 내려준다
 * (브라우저 연결 수를 아끼고 토스 호출을 서버에서 캐시하기 위함). 일부만 실패해도 나머지는 내려주고,
 * 실패한 항목은 null 로 둔다. 데이터는 일 단위로 갱신되므로 짧은 TTL 캐시를 쓴다.
 */
const FLOWS_TTL_MS = 5 * 60 * 1000;
const flowsCache = new Map<string, { at: number; body: unknown }>();
const FLOW_ENDPOINTS = {
  investor: 'investor-trading',
  program: 'program-trades',
  shortSelling: 'short-selling',
  credit: 'credit-trades',
  lending: 'securities-lending',
} as const;

marketRouter.get('/stocks/:symbol/flows', async (req, res, next) => {
  try {
    const symbol = req.params.symbol.toUpperCase();
    if (!/^\d[A-Z0-9]{5}$/.test(symbol)) {
      res.status(400).json({ error: { message: 'KR symbol only' } });
      return;
    }
    const count = Math.min(Math.max(Number(req.query.count) || 40, 1), 100);
    const cacheKey = `${symbol}:${count}`;
    const cached = flowsCache.get(cacheKey);
    if (cached && Date.now() - cached.at < FLOWS_TTL_MS) {
      res.json(cached.body);
      return;
    }

    const entries = Object.entries(FLOW_ENDPOINTS);
    const settled = await Promise.allSettled(
      entries.map(([, path]) =>
        tossRequest<{ result: { records: unknown[] } }>({
          path: `/api/v1/stocks/${symbol}/${path}`,
          query: { count },
        })
      )
    );

    const result: Record<string, unknown[] | null> = {};
    settled.forEach((outcome, index) => {
      result[entries[index][0]] = outcome.status === 'fulfilled' ? outcome.value.result.records : null;
    });

    // 전부 실패하면 캐시하지 않고 오류로 응답(일시 장애를 5분간 굳히지 않는다).
    if (Object.values(result).every((value) => value === null)) {
      const firstError = settled.find((o) => o.status === 'rejected') as PromiseRejectedResult | undefined;
      throw firstError?.reason ?? new Error('flows unavailable');
    }

    const body = { result };
    flowsCache.set(cacheKey, { at: Date.now(), body });
    res.json(body);
  } catch (error) {
    next(error);
  }
});

marketRouter.get('/prices/:symbol', async (req, res, next) => {
  try {
    const data = await tossRequest({
      path: '/api/v1/prices',
      query: { symbols: req.params.symbol.toUpperCase() },
    });
    res.json(data);
  } catch (error) {
    next(error);
  }
});

marketRouter.get('/orderbook/:symbol', async (req, res, next) => {
  try {
    const data = await tossRequest({
      path: '/api/v1/orderbook',
      query: { symbol: req.params.symbol.toUpperCase() },
    });
    res.json(data);
  } catch (error) {
    next(error);
  }
});

marketRouter.get('/trades/:symbol', async (req, res, next) => {
  try {
    const data = await tossRequest({
      path: '/api/v1/trades',
      query: {
        symbol: req.params.symbol.toUpperCase(),
        count: req.query.count ? Number(req.query.count) : 30,
      },
    });
    res.json(data);
  } catch (error) {
    next(error);
  }
});

marketRouter.get('/candles/:symbol', async (req, res, next) => {
  try {
    const interval = ((req.query.interval as string) ?? '1m') as SupportedCandleInterval;
    const count = req.query.count ? Number(req.query.count) : 120;
    const before = req.query.before ? String(req.query.before) : undefined;

    if (isNativeInterval(interval)) {
      const data = await tossRequest({
        path: '/api/v1/candles',
        query: {
          symbol: req.params.symbol.toUpperCase(),
          interval,
          count,
          before,
          adjusted: req.query.adjusted !== 'false',
        },
      });
      res.json(data);
      return;
    }

    const sourceInterval = getSourceInterval(interval);
    const sourceCount = getRequiredSourceCount(interval, count);
    const source = await fetchSourceCandles({
      symbol: req.params.symbol.toUpperCase(),
      interval: sourceInterval,
      count: sourceCount,
      before,
      adjusted: req.query.adjusted !== 'false',
    });

    const aggregated = aggregateCandles(source.candles, interval).slice(-count);
    const nextBefore =
      aggregated.length > 0 && source.nextBefore !== null ? aggregated[0].timestamp : null;

    res.json({
      result: {
        candles: aggregated,
        nextBefore,
      },
    });
  } catch (error) {
    next(error);
  }
});

marketRouter.get('/snapshot/:symbol', async (req, res, next) => {
  try {
    const symbol = req.params.symbol.toUpperCase();

    const priceRes = await tossRequest({
      path: '/api/v1/prices',
      query: { symbols: symbol },
    });
    const orderbookRes = await tossRequest({
      path: '/api/v1/orderbook',
      query: { symbol },
    });
    const tradesRes = await tossRequest({
      path: '/api/v1/trades',
      query: { symbol, count: 30 },
    });

    const price = priceRes as { result: unknown };
    const orderbook = orderbookRes as { result: unknown };
    const trades = tradesRes as { result: unknown };

    res.json({
      result: {
        price: price.result,
        orderbook: orderbook.result,
        trades: trades.result,
      },
    });
  } catch (error) {
    next(error);
  }
});

marketRouter.get('/exchange-rate', async (req, res, next) => {
  try {
    const data = await tossRequest({
      path: '/api/v1/exchange-rate',
      query: {
        baseCurrency: (req.query.baseCurrency as string) ?? 'USD',
        quoteCurrency: (req.query.quoteCurrency as string) ?? 'KRW',
        dateTime: req.query.dateTime ? String(req.query.dateTime) : undefined,
      },
    });
    res.json(data);
  } catch (error) {
    next(error);
  }
});

interface KrSession {
  startTime: string;
  endTime: string;
}
interface KrDay {
  date: string;
  integrated?: {
    preMarket?: KrSession | null;
    regularMarket?: KrSession | null;
    afterMarket?: KrSession | null;
  } | null;
}

/** 국내 캘린더(통합 KRX+NXT)를 미국 캘린더와 같은 모양으로 — 클라이언트의 세션 판정 로직을 그대로 쓰기 위함. */
function normalizeKrDay(day: KrDay) {
  const h = day.integrated;
  return {
    date: day.date,
    preMarket: h?.preMarket ?? null,
    regularMarket: h?.regularMarket ?? null,
    afterMarket: h?.afterMarket ?? null,
  };
}

marketRouter.get('/market-calendar/kr', async (_req, res, next) => {
  try {
    const data = await tossRequest<{
      result: { today: KrDay; previousBusinessDay: KrDay; nextBusinessDay: KrDay };
    }>({ path: '/api/v1/market-calendar/KR' });
    const { today, previousBusinessDay, nextBusinessDay } = data.result;
    res.json({
      ...data,
      result: {
        today: normalizeKrDay(today),
        previousBusinessDay: normalizeKrDay(previousBusinessDay),
        nextBusinessDay: normalizeKrDay(nextBusinessDay),
      },
    });
  } catch (error) {
    next(error);
  }
});

marketRouter.get('/market-calendar/us', async (_req, res, next) => {
  try {
    const data = await tossRequest({ path: '/api/v1/market-calendar/US' });
    res.json(data);
  } catch (error) {
    next(error);
  }
});
