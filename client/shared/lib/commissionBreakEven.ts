import { formatMoney, formatSignedPercent } from './formatHoldings';
import { ceilToKrTick } from './priceTick';
import type { MicrostructureBias } from './marketMicrostructure';

export interface MarketMetric {
  id: string;
  label: string;
  value: string;
  bias: MicrostructureBias;
}

// API 가 주는 commissionRate 는 소수 비율(예: "0.001" = 0.1%, "0.00015" = 0.015%) — 퍼센트로 변환해 쓴다.
const DEFAULT_COMMISSION_RATE_PERCENT = { US: 0.1, KR: 0.015 } as const;

export type CommissionMarket = 'US' | 'KR';

function roundUsdPrice(price: number) {
  return Math.round(price * 100) / 100;
}

/** 시장별 매매 수수료율(%). 응답에 없으면 보수적 기본값(미국 0.1%, 국내 0.015%). */
export function resolveCommissionRatePercent(
  commissions: { marketCountry: string; commissionRate: string }[] | undefined,
  market: CommissionMarket
) {
  const entry = commissions?.find((c) =>
    market === 'US' ? c.marketCountry === 'US' || c.marketCountry === 'USA' : c.marketCountry === 'KR'
  );
  const ratio = entry ? Number(entry.commissionRate) : undefined;
  return ratio !== undefined && Number.isFinite(ratio)
    ? ratio * 100
    : DEFAULT_COMMISSION_RATE_PERCENT[market];
}

export function resolveUsCommissionRatePercent(
  commissions?: { marketCountry: string; commissionRate: string }[]
) {
  return resolveCommissionRatePercent(commissions, 'US');
}

/** 종목 통화 → 수수료 시장. */
export function commissionMarketOf(currency?: string): CommissionMarket {
  return currency === 'KRW' ? 'KR' : 'US';
}

export function calculateRoundTripBreakEvenSellPrice(
  averagePrice: number,
  commissionRatePercent: number,
  currency?: string,
  sellTaxRatePercent = 0
) {
  // 왕복 수수료(매수·매도) + 매도 제세금. 국내 매도 시 증권거래세 등이 붙는다.
  const rate = commissionRatePercent / 100;
  const price = averagePrice * (1 + rate * 2 + sellTaxRatePercent / 100);
  return currency === 'KRW' ? ceilToKrTick(price) : roundUsdPrice(price);
}

/**
 * 손익분기(왕복 수수료 반영 본전 매도가) 단일 지표. 보유(평단>0) 중일 때만 의미가 있어
 * 미보유 시 undefined 를 반환한다 — 호출부(보유 포지션 행)에서 보유 시에만 렌더한다.
 * 수수료율은 본 값에 이미 녹아 있으므로 별도 '수수료' 지표는 두지 않는다.
 */
export function buildBreakEvenMetric(params: {
  holdingAveragePrice?: number;
  currentPrice?: number;
  commissionRatePercent?: number;
  currency?: string;
  /** 매도 제세금율(%) — 보유 비용 스냅샷에서 역산한 값(국내). 없으면 0. */
  sellTaxRatePercent?: number;
}): MarketMetric | undefined {
  const { holdingAveragePrice, currentPrice, commissionRatePercent, currency, sellTaxRatePercent } =
    params;

  if (!holdingAveragePrice || holdingAveragePrice <= 0) return undefined;

  const rate = commissionRatePercent ?? DEFAULT_COMMISSION_RATE_PERCENT[commissionMarketOf(currency)];
  const breakEvenPrice = calculateRoundTripBreakEvenSellPrice(
    holdingAveragePrice,
    rate,
    currency,
    sellTaxRatePercent
  );
  const distancePercent =
    currentPrice !== undefined && currentPrice > 0
      ? ((breakEvenPrice - currentPrice) / currentPrice) * 100
      : undefined;

  let value = formatMoney(breakEvenPrice, currency);
  if (distancePercent !== undefined) {
    value =
      distancePercent <= 0 ? `도달 (${value})` : `+${distancePercent.toFixed(2)}% (${value})`;
  }

  return {
    id: 'break-even',
    label: '손익분기',
    value,
    bias: distancePercent !== undefined && distancePercent <= 0 ? 'bullish' : 'neutral',
  };
}

export function buildBuyBreakEvenHint(
  buyPrice: number,
  commissionRatePercent: number,
  currency?: string
): string {
  const breakEven = calculateRoundTripBreakEvenSellPrice(buyPrice, commissionRatePercent, currency);
  // 국내는 매도 시 증권거래세가 별도로 붙는데 매수 전에는 정확한 세율을 알 수 없어 수수료 기준만 보여준다.
  const taxNote = currency === 'KRW' ? ' · 거래세 별도' : '';
  const markup = buyPrice > 0 ? ((breakEven - buyPrice) / buyPrice) * 100 : undefined;
  const markupText = markup !== undefined ? formatSignedPercent(markup / 100, markup) : undefined;
  return markupText
    ? `매수 후 손익분기 ${formatMoney(breakEven, currency)} (${markupText})${taxNote}`
    : `매수 후 손익분기 ${formatMoney(breakEven, currency)}${taxNote}`;
}
