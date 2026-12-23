import { useEffect, useMemo, useState } from 'react';
import {
  buildDayChangeMetric,
  buildDayPriceMetrics,
} from '../shared/lib/marketAnalytics';
import {
  buildBreakEvenMetric,
  commissionMarketOf,
  resolveCommissionRatePercent,
} from '../shared/lib/commissionBreakEven';
import { buildHoldingPositionSnapshot } from '../shared/lib/holdingTarget';
import { type MicrostructureBias } from '../shared/lib/marketMicrostructure';
import { formatMoney } from '../shared/lib/formatHoldings';
import { Typography } from '../shared/ui/Typography';
import { formatWarningSummary } from '../shared/lib/warningLabels';
import { describeHalt, shouldShowHalt } from '../shared/lib/tradeHalts';
import { resolveUsMarketSession, type UsMarketSessionKind } from '../shared/lib/usMarketCalendar';
import type {
  CandleInterval,
  ChartCandle,
  CommissionRaw,
  HoldingItem,
  TradeHaltRaw,
  UsMarketCalendarRaw,
} from '../shared/types';

interface ChartMarketContextPanelProps {
  currency?: string;
  marketCalendar?: UsMarketCalendarRaw | null;
  calendarError?: string | null;
  calendarLoading?: boolean;
  candles?: ChartCandle[];
  candleInterval?: CandleInterval;
  currentPrice?: number;
  previousClose?: number;
  holding?: HoldingItem;
  profitLossRate?: number;
  targetProfitRatePercent: number;
  commissions?: CommissionRaw[];
  warnings?: string[];
  /** Nasdaq 거래정지 정보(현재 종목). */
  halt?: TradeHaltRaw;
}

interface ContextMetric {
  id: string;
  label: string;
  value: string;
  bias: MicrostructureBias;
}

function getSessionClassName(kind: UsMarketSessionKind) {
  switch (kind) {
    case 'day':
    case 'pre':
    case 'regular':
    case 'after':
      return 'market-context__session--open';
    case 'holiday':
      return 'market-context__session--holiday';
    case 'closed':
      return 'market-context__session--closed';
    default:
      return 'market-context__session--unknown';
  }
}

function getMetricClassName(bias: MicrostructureBias) {
  switch (bias) {
    case 'bullish':
      return 'market-context__metric--bullish';
    case 'bearish':
      return 'market-context__metric--bearish';
    default:
      return 'market-context__metric--neutral';
  }
}

function getProfitClassName(rate?: number) {
  if (rate === undefined || rate === 0) return 'market-context__metric--neutral';
  return rate > 0 ? 'market-context__metric--bullish' : 'market-context__metric--bearish';
}

function MetricRow({ label, metrics }: { label: string; metrics: ContextMetric[] }) {
  if (metrics.length === 0) return null;

  return (
    <div className="market-context__row">
      <Typography size={12} className="market-context__row-label">{label}</Typography>
      <div className="market-context__metrics">
        {metrics.map((metric) => (
          <span
            key={metric.id}
            className={`market-context__metric ${getMetricClassName(metric.bias)}`}
          >
            <Typography size={12} className="market-context__metric-label">{metric.label}</Typography>
            <Typography size={12} className="market-context__metric-value">{metric.value}</Typography>
          </span>
        ))}
      </div>
    </div>
  );
}

export function ChartMarketContextPanel({
  currency,
  marketCalendar,
  calendarError,
  calendarLoading = false,
  candles = [],
  candleInterval = '1m',
  currentPrice,
  previousClose,
  holding,
  profitLossRate,
  targetProfitRatePercent,
  commissions = [],
  warnings = [],
  halt,
}: ChartMarketContextPanelProps) {
  const [now, setNow] = useState(() => new Date());

  useEffect(() => {
    const timer = setInterval(() => setNow(new Date()), 1000);
    return () => clearInterval(timer);
  }, []);

  const session = useMemo(
    () => resolveUsMarketSession(marketCalendar, now),
    [marketCalendar, now]
  );

  const commissionRatePercent = useMemo(
    () => resolveCommissionRatePercent(commissions, commissionMarketOf(currency)),
    [commissions, currency]
  );

  const position = useMemo(
    () =>
      buildHoldingPositionSnapshot({
        holding,
        currentPrice,
        profitLossRate,
        targetProfitRatePercent,
        commissionRatePercent,
      }),
    [currentPrice, holding, profitLossRate, targetProfitRatePercent, commissionRatePercent]
  );

  const dayPriceMetrics = useMemo(
    () => buildDayPriceMetrics(candles, candleInterval, currentPrice),
    [candleInterval, candles, currentPrice]
  );

  const dayChangeMetric = useMemo(
    () => buildDayChangeMetric(previousClose, currentPrice, currency),
    [previousClose, currentPrice, currency]
  );

  // 국내 매도 제세금율 — 보유 비용 스냅샷(예상 세금 ÷ 평가금액)에서 역산. 미국은 해당 없음.
  const sellTaxRatePercent =
    currency === 'KRW' && holding?.costTax && holding.marketValue && holding.marketValue > 0
      ? (holding.costTax / holding.marketValue) * 100
      : undefined;

  const breakEvenMetric = useMemo(
    () =>
      buildBreakEvenMetric({
        holdingAveragePrice: holding?.averagePrice,
        currentPrice,
        commissionRatePercent,
        currency,
        sellTaxRatePercent,
      }),
    [commissionRatePercent, currentPrice, holding?.averagePrice, currency, sellTaxRatePercent]
  );

  const warningSummary = formatWarningSummary(warnings);
  const haltSummary = shouldShowHalt(halt, now.getTime()) ? describeHalt(halt, now.getTime()) : null;

  const sessionDetail = session.unavailable
    ? (calendarError ??
      (calendarLoading ? '장 정보 불러오는 중…' : '장 정보를 불러오지 못했습니다'))
    : [session.detail, session.countdown ? `남은 ${session.countdown}` : undefined]
        .filter(Boolean)
        .join(' · ');

  return (
    <div className="market-context" aria-live="polite">
      <div className="market-context__row">
        <Typography size={12} className="market-context__row-label">장 상태</Typography>
        <div className="market-context__row-content">
          <Typography size={12} className={`market-context__session ${getSessionClassName(session.kind)}`}>
            {session.label}
          </Typography>
          <Typography size={12} className="market-context__detail">{sessionDetail}</Typography>
        </div>
      </div>

      <MetricRow label="당일·변동" metrics={[dayChangeMetric, ...dayPriceMetrics]} />

      {position.visible && (
        <div className="market-context__row">
          <Typography size={12} className="market-context__row-label">보유 포지션</Typography>
          <div className="market-context__metrics">
            <span className="market-context__metric market-context__metric--neutral">
              <Typography size={12} className="market-context__metric-label">평단</Typography>
              <Typography size={12} className="market-context__metric-value">
                {formatMoney(position.averagePrice, currency)}
              </Typography>
            </span>
            <span
              className={`market-context__metric ${getProfitClassName(position.profitLossRate)}`}
            >
              <Typography size={12} className="market-context__metric-label">실수익률</Typography>
              <Typography size={12} className="market-context__metric-value">{position.profitLossRateLabel}</Typography>
            </span>
            {breakEvenMetric && (
              <span
                className={`market-context__metric ${getMetricClassName(breakEvenMetric.bias)}`}
              >
                <Typography size={12} className="market-context__metric-label">{breakEvenMetric.label}</Typography>
                <Typography size={12} className="market-context__metric-value">{breakEvenMetric.value}</Typography>
              </span>
            )}
            <span
              className={`market-context__metric ${
                position.distanceToTargetPercent !== undefined &&
                position.distanceToTargetPercent <= 0
                  ? 'market-context__metric--bullish'
                  : 'market-context__metric--neutral'
              }`}
            >
              <Typography size={12} className="market-context__metric-label">
                목표 {position.targetProfitRatePercent}%
              </Typography>
              <Typography size={12} className="market-context__metric-value">{position.distanceToTargetLabel}</Typography>
            </span>
          </div>
        </div>
      )}

      {haltSummary && (
        <div className="market-context__row">
          <Typography size={12} className="market-context__row-label">거래정지</Typography>
          <div className="market-context__row-content">
            <Typography
              size={12}
              className={`market-context__halt ${haltSummary.active ? 'market-context__halt--active' : 'market-context__halt--resumed'}`}
            >
              {haltSummary.status}
            </Typography>
            <Typography size={12} className="market-context__detail">{haltSummary.detail}</Typography>
          </div>
        </div>
      )}

      {warningSummary && (
        <div className="market-context__row">
          <Typography size={12} className="market-context__row-label">종목 경고</Typography>
          <div className="market-context__row-content">
            <Typography size={12} className="market-context__warning">{warningSummary}</Typography>
          </div>
        </div>
      )}
    </div>
  );
}
