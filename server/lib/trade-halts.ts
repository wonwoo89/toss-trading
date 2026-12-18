/**
 * Nasdaq Trade Halts RSS (https://www.nasdaqtrader.com/rss.aspx?feed=tradehalts)
 * 토스 API 와 무관한 외부 출처 — 거래정지/변동성 정지 종목을 알려준다. 시각은 미 동부시간(ET).
 *
 * 브라우저에서는 CORS 때문에 직접 읽을 수 없어 BFF 가 받아 가공해 내려준다.
 * 피드는 분당 1회 갱신(cache-control: max-age=55)이고 CDN(Imperva) 뒤에 있어, 모든 클라이언트가
 * 한 번의 요청을 공유하도록 서버에서 짧게 캐시한다(과도한 호출 → 차단 위험 방지).
 */

const FEED_URL = 'https://www.nasdaqtrader.com/rss.aspx?feed=tradehalts';
const CACHE_TTL_MS = 20_000;
const FETCH_TIMEOUT_MS = 8_000;

export interface TradeHalt {
  symbol: string;
  name: string;
  market: string;
  reasonCode: string;
  /** epoch ms. 시각 정보가 없으면 null. */
  haltedAt: number | null;
  /** 시세 재개(quote) 예정/실제 시각. 없으면 아직 재개 일정 미정. */
  resumptionQuoteAt: number | null;
  /** 거래 재개 시각 — 값이 있으면 이미 거래가 재개됐다는 뜻. */
  resumptionTradeAt: number | null;
}

const etFormatter = new Intl.DateTimeFormat('en-US', {
  timeZone: 'America/New_York',
  hourCycle: 'h23',
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
  hour: '2-digit',
  minute: '2-digit',
  second: '2-digit',
});

/** 주어진 UTC 시각의 뉴욕 오프셋(ms, UTC - ET). 서머타임을 자동 반영. */
function etOffsetMs(utcMs: number): number {
  const parts = Object.fromEntries(
    etFormatter.formatToParts(new Date(utcMs)).map((p) => [p.type, p.value])
  );
  const asUtc = Date.UTC(
    Number(parts.year),
    Number(parts.month) - 1,
    Number(parts.day),
    Number(parts.hour),
    Number(parts.minute),
    Number(parts.second)
  );
  return asUtc - Math.floor(utcMs / 1000) * 1000;
}

/** "12/04/2026" + "09:45:43(.360)" → epoch ms (ET 로 해석). 비어 있으면 null. */
export function parseEtDateTime(dateText: string, timeText: string): number | null {
  const d = dateText.trim();
  const t = timeText.trim();
  if (!d || !t) return null;
  const dm = /^(\d{2})\/(\d{2})\/(\d{4})$/.exec(d);
  const tm = /^(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,3}))?$/.exec(t);
  if (!dm || !tm) return null;
  const ms = tm[4] ? Number(tm[4].padEnd(3, '0')) : 0;
  const wallAsUtc = Date.UTC(
    Number(dm[3]),
    Number(dm[1]) - 1,
    Number(dm[2]),
    Number(tm[1]),
    Number(tm[2]),
    Number(tm[3]),
    ms
  );
  // 벽시계(ET) → UTC: 오프셋은 결과 시각 기준이라 한 번 보정 후 재확인(서머타임 경계 대응).
  let guess = wallAsUtc - etOffsetMs(wallAsUtc);
  guess = wallAsUtc - etOffsetMs(guess);
  return guess;
}

function decodeXml(text: string): string {
  return text
    .replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, '&')
    .trim();
}

function field(item: string, name: string): string {
  const m = new RegExp(`<ndaq:${name}>([\\s\\S]*?)</ndaq:${name}>`).exec(item);
  return m ? decodeXml(m[1]) : '';
}

export function parseTradeHalts(xml: string): TradeHalt[] {
  const out: TradeHalt[] = [];
  for (const m of xml.matchAll(/<item>([\s\S]*?)<\/item>/g)) {
    const item = m[1];
    const symbol = field(item, 'IssueSymbol').toUpperCase();
    if (!symbol) continue;
    const resumptionDate = field(item, 'ResumptionDate');
    out.push({
      symbol,
      name: field(item, 'IssueName'),
      market: field(item, 'Market'),
      reasonCode: field(item, 'ReasonCode'),
      haltedAt: parseEtDateTime(field(item, 'HaltDate'), field(item, 'HaltTime')),
      resumptionQuoteAt: parseEtDateTime(resumptionDate, field(item, 'ResumptionQuoteTime')),
      resumptionTradeAt: parseEtDateTime(resumptionDate, field(item, 'ResumptionTradeTime')),
    });
  }
  return out;
}

/** 종목별 가장 최근 정지 1건만 남긴다(같은 날 정지→재개→재정지 반복 대응). */
export function latestBySymbol(halts: TradeHalt[]): TradeHalt[] {
  const bySymbol = new Map<string, TradeHalt>();
  for (const h of halts) {
    const cur = bySymbol.get(h.symbol);
    if (cur && (cur.haltedAt ?? -Infinity) >= (h.haltedAt ?? -Infinity)) continue;
    bySymbol.set(h.symbol, h);
  }
  return [...bySymbol.values()];
}

let cache: { at: number; data: TradeHalt[] } | null = null;
let inflight: Promise<TradeHalt[]> | null = null;

async function fetchFeed(): Promise<TradeHalt[]> {
  const response = await fetch(FEED_URL, { signal: AbortSignal.timeout(FETCH_TIMEOUT_MS) });
  if (!response.ok) {
    throw new Error(`Nasdaq 거래정지 피드 오류 (HTTP ${response.status})`);
  }
  return latestBySymbol(parseTradeHalts(await response.text()));
}

/** 캐시(20초) + 동시 요청 합치기. 실패 시 직전 캐시가 있으면 그대로 돌려준다(없으면 throw). */
export async function getTradeHalts(): Promise<TradeHalt[]> {
  const now = Date.now();
  if (cache && now - cache.at < CACHE_TTL_MS) return cache.data;
  if (!inflight) {
    inflight = fetchFeed()
      .then((data) => {
        cache = { at: Date.now(), data };
        return data;
      })
      .catch((error: unknown) => {
        if (cache) return cache.data;
        throw error;
      })
      .finally(() => {
        inflight = null;
      });
  }
  return inflight;
}
