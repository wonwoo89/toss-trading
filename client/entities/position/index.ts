// Position entity (FSD)
// 포트폴리오 holdings / openOrders 관련

import type { HoldingItem, Order } from '../../shared/types';

export type { HoldingItem, Order };

// Selectors
export function selectHoldingBySymbol(holdings: HoldingItem[], symbol?: string) {
  if (!symbol) return undefined;
  return holdings.find((h) => h.symbol?.toUpperCase() === symbol.toUpperCase());
}

export function selectOpenOrdersBySymbol(openOrders: Order[], symbol?: string) {
  if (!symbol) return [];
  return openOrders.filter((o) => o.symbol?.toUpperCase() === symbol.toUpperCase());
}

// Basic formatters (moved/added for entity ownership)
export function formatHoldingValue(
  holding: HoldingItem | undefined,
  currentPrice?: number
): string {
  if (!holding || holding.quantity <= 0) return '—';
  const price = currentPrice ?? holding.marketValue ?? holding.averagePrice ?? 0;
  const value = holding.quantity * price;
  return `$${value.toFixed(2)}`;
}

export function formatPositionSummary(holdings: HoldingItem[]): {
  totalQuantity: number;
  totalValue: number;
  count: number;
} {
  const active = holdings.filter((h) => h.quantity > 0);
  const totalQuantity = active.reduce((sum, h) => sum + h.quantity, 0);
  const totalValue = active.reduce(
    (sum, h) => sum + (h.marketValue ?? h.quantity * (h.averagePrice ?? 0)),
    0
  );
  return {
    totalQuantity,
    totalValue,
    count: active.length,
  };
}

// Simple Position type for the feature
export interface Position {
  holding?: HoldingItem;
  openOrders: Order[];
  hasPosition: boolean;
  formattedValue: string;
}

// Basic portfolio summary using entity logic (for feature to use)
export function computePortfolioSummary(holdings: HoldingItem[]) {
  const summary = formatPositionSummary(holdings);
  const totalProfitLoss = holdings.reduce((sum, h) => sum + (h.profitLoss ?? 0), 0);
  const totalProfitLossRate =
    summary.totalValue > 0 ? totalProfitLoss / summary.totalValue : undefined;
  return {
    ...summary,
    totalProfitLoss,
    totalProfitLossRate,
  };
}

// Re-export position-related formatters from shared/lib for entity ownership (FSD)
export {
  formatProfitLoss,
  formatSignedPercent,
  formatSignedUsd,
} from '../../shared/lib/formatHoldings';

// Domain mappers (adapters from raw kept in shared/lib; re-exported here for FSD entity ownership)
export {
  mapHoldingItem,
  mapHoldings,
  mapOrders,
  findHoldingBySymbol,
} from '../../shared/lib/mapPortfolio';

// Pure domain operations on HoldingItem/Order (source moved here for entity ownership)
export function resolveLiveProfitLoss(
  holding: HoldingItem,
  liveMarketValue: number
): { profitLoss?: number; profitLossRate?: number } {
  const purchaseAmount = holding.purchaseAmount;
  if (purchaseAmount === undefined) {
    return {
      profitLoss: holding.profitLoss,
      profitLossRate: holding.profitLossRate,
    };
  }

  const apiMarketValue = holding.marketValue;
  const apiAfterCostProfit = holding.profitLoss;

  if (apiMarketValue === undefined || apiAfterCostProfit === undefined) {
    const grossProfit = liveMarketValue - purchaseAmount;
    return {
      profitLoss: grossProfit,
      profitLossRate: purchaseAmount !== 0 ? grossProfit / purchaseAmount : undefined,
    };
  }

  const grossProfitAtApi = apiMarketValue - purchaseAmount;
  const costDeduction = grossProfitAtApi - apiAfterCostProfit;
  const profitLoss = liveMarketValue - purchaseAmount - costDeduction;
  const profitLossRate = purchaseAmount !== 0 ? profitLoss / purchaseAmount : undefined;

  return { profitLoss, profitLossRate };
}

/** 통화가 다른 금액은 직접 비교할 수 없어 USD 종목을 먼저, 그 외(KRW)를 뒤에 둔다. */
function currencyRank(holding: HoldingItem) {
  return holding.currency === 'KRW' ? 1 : 0;
}

export function sortHoldingsByMarketValue(holdings: HoldingItem[]): HoldingItem[] {
  return [...holdings].sort((a, b) => {
    const rankDiff = currencyRank(a) - currencyRank(b);
    if (rankDiff !== 0) return rankDiff;
    const marketValueDiff = (b.marketValue ?? 0) - (a.marketValue ?? 0);
    if (marketValueDiff !== 0) return marketValueDiff;
    return a.symbol.localeCompare(b.symbol);
  });
}

export type HoldingsSort =
  | 'marketValue'
  | 'profitRateDesc'
  | 'profitRateAsc'
  | 'profitLoss'
  | 'name';

export const HOLDINGS_SORT_OPTIONS: { value: HoldingsSort; label: string }[] = [
  { value: 'marketValue', label: '평가금액 순' },
  { value: 'profitRateDesc', label: '수익률 높은 순' },
  { value: 'profitRateAsc', label: '수익률 낮은 순' },
  { value: 'profitLoss', label: '평가손익 순' },
  { value: 'name', label: '이름 순' },
];

/**
 * 보유 종목 표시 순서. 값이 없는 종목(수익률·손익 미제공)은 어떤 정렬에서도 맨 뒤로 보낸다.
 * 동률은 평가금액 → 티커 순으로 정해 폴링 때마다 행 순서가 뒤바뀌지 않게 한다.
 */
export function sortHoldings(holdings: HoldingItem[], sort: HoldingsSort): HoldingItem[] {
  const byMarketValue = (a: HoldingItem, b: HoldingItem) => {
    const rankDiff = currencyRank(a) - currencyRank(b);
    if (rankDiff !== 0) return rankDiff;
    const diff = (b.marketValue ?? 0) - (a.marketValue ?? 0);
    return diff !== 0 ? diff : a.symbol.localeCompare(b.symbol);
  };
  if (sort === 'marketValue') return sortHoldingsByMarketValue(holdings);

  const compareNullable = (
    a: number | undefined,
    b: number | undefined,
    direction: 'desc' | 'asc'
  ) => {
    const aMissing = a === undefined || !Number.isFinite(a);
    const bMissing = b === undefined || !Number.isFinite(b);
    if (aMissing || bMissing) return aMissing === bMissing ? 0 : aMissing ? 1 : -1;
    return direction === 'desc' ? b - a : a - b;
  };

  return [...holdings].sort((a, b) => {
    let diff = 0;
    if (sort === 'profitRateDesc')
      diff = compareNullable(a.profitLossRate, b.profitLossRate, 'desc');
    else if (sort === 'profitRateAsc')
      diff = compareNullable(a.profitLossRate, b.profitLossRate, 'asc');
    else if (sort === 'profitLoss')
      diff =
        currencyRank(a) - currencyRank(b) || compareNullable(a.profitLoss, b.profitLoss, 'desc');
    else if (sort === 'name') diff = a.symbol.localeCompare(b.symbol);
    return diff !== 0 ? diff : byMarketValue(a, b);
  });
}

// (필요시 formatHoldings 등 범용 포맷은 shared/lib 유지, position 관련은 여기 집중)
