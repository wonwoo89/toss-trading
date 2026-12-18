import { useEffect, useRef, useSyncExternalStore } from 'react';
import { api } from '../shared/api/client';
import { unwrapResult } from '../shared/lib/parse';
import {
  clearViewedSymbols,
  getViewedSymbols,
  removeViewedSymbol,
  setViewedSymbolNames,
  subscribeViewedSymbols,
} from '../shared/lib/viewedSymbolsPreference';
import type { HoldingItem } from '../shared/types';
import { Typography } from '../shared/ui/Typography';

interface RecentViewedListProps {
  holdings: HoldingItem[];
  activeSymbol?: string;
  onSelect: (symbol: string) => void;
}

/** 이름 조회 한 번에 보내는 심볼 수(토스 /stocks 는 콤마 구분 다건 조회). */
const NAME_BATCH = 50;

/**
 * 보유 종목 패널의 '최근' 탭 — 지금까지 조회한 종목을 최신순으로 보여준다.
 * 보유 중이면 수량을 함께 표시하고, 이름이 없는 종목은 한글명을 조회해 채운다.
 */
export function RecentViewedList({ holdings, activeSymbol, onSelect }: RecentViewedListProps) {
  const entries = useSyncExternalStore(subscribeViewedSymbols, getViewedSymbols);
  // 이름 조회를 이미 시도한 심볼 — 실패한 종목을 폴링처럼 반복 조회하지 않는다.
  const triedRef = useRef(new Set<string>());

  useEffect(() => {
    const holdingNames = new Map(holdings.map((h) => [h.symbol.toUpperCase(), h.name]));
    const missing = entries.filter((e) => !e.name && !triedRef.current.has(e.symbol));
    if (missing.length === 0) return;

    // 보유 종목명은 이미 알고 있으므로 네트워크 없이 채운다.
    const fromHoldings: Record<string, string> = {};
    const toFetch: string[] = [];
    for (const e of missing) {
      const held = holdingNames.get(e.symbol);
      if (held) fromHoldings[e.symbol] = held;
      else toFetch.push(e.symbol);
      triedRef.current.add(e.symbol);
    }
    if (Object.keys(fromHoldings).length > 0) setViewedSymbolNames(fromHoldings);
    if (toFetch.length === 0) return;

    let cancelled = false;
    void (async () => {
      for (let i = 0; i < toFetch.length; i += NAME_BATCH) {
        const batch = toFetch.slice(i, i + NAME_BATCH);
        try {
          const stocks = unwrapResult(await api.getStock(batch.join(',')));
          if (cancelled) return;
          setViewedSymbolNames(
            Object.fromEntries(stocks.map((s) => [s.symbol.toUpperCase(), s.name]))
          );
        } catch {
          // 이름은 부가 정보 — 실패해도 티커만 표시한다.
        }
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [entries, holdings]);

  if (entries.length === 0) {
    return (
      <Typography size={14} as="p" className="hint">
        조회한 종목이 없습니다.
      </Typography>
    );
  }

  const heldQuantity = new Map(holdings.map((h) => [h.symbol.toUpperCase(), h.quantity]));

  return (
    <>
      <ul className="portfolio-holdings-list__items">
        {entries.map((entry) => {
          const isActive = entry.symbol === activeSymbol?.toUpperCase();
          const quantity = heldQuantity.get(entry.symbol);
          return (
            <li key={entry.symbol} className="portfolio-holding-row recent-viewed-row">
              <button
                type="button"
                className={`portfolio-holding-item recent-viewed-item${isActive ? ' is-active' : ''}`}
                onClick={() => onSelect(entry.symbol)}
              >
                <span className="recent-viewed-item__label">
                  <Typography size={14} className="recent-viewed-item__symbol">
                    {entry.symbol}
                  </Typography>
                  {entry.name && (
                    <Typography size={12} truncate className="recent-viewed-item__name">
                      {entry.name}
                    </Typography>
                  )}
                </span>
                {quantity !== undefined && (
                  <Typography size={12} className="portfolio-holding-item__qty">
                    보유 {quantity.toLocaleString('en-US', { maximumFractionDigits: 4 })}주
                  </Typography>
                )}
              </button>
              <button
                type="button"
                className="portfolio-holding-hide recent-viewed-remove"
                title="목록에서 제거"
                aria-label={`${entry.symbol} 최근 목록에서 제거`}
                onClick={() => removeViewedSymbol(entry.symbol)}
              >
                ✕
              </button>
            </li>
          );
        })}
      </ul>
      <button type="button" className="recent-viewed__clear" onClick={clearViewedSymbols}>
        <Typography size={12}>전체 지우기</Typography>
      </button>
    </>
  );
}
