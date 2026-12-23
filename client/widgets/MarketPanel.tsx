import { SegmentedControl } from '../shared/ui/SegmentedControl';
import { lazy, Suspense, useMemo, useState } from 'react';
// lightweight-charts(차트 청크)를 지연 로드 → 주문폼/시세가 먼저 그려진다.
const CandleChart = lazy(() =>
  import('./CandleChart').then((m) => ({ default: m.CandleChart }))
);
import { useTradeHalt } from '../shared/hooks/useTradeHalt';
import { ChartMarketContextPanel } from './ChartMarketContextPanel';
import { EvidencePanel } from './EvidencePanel';
import { ChartOptionsMenu } from './ChartOptionsMenu';
import { Button } from '../shared/ui/Button';
import { StockLabel } from './StockLabel';
import {
  getStoredBollingerVisible,
  setStoredBollingerVisible,
} from '../shared/lib/bollingerVisiblePreference';
import {
  getStoredSupertrendVisible,
  setStoredSupertrendVisible,
} from '../shared/lib/supertrendVisiblePreference';
import {
  getStoredVolumeProfileBins,
  getStoredVolumeProfileMode,
  getStoredVolumeProfileVisible,
  setStoredVolumeProfileBins,
  setStoredVolumeProfileMode,
  setStoredVolumeProfileVisible,
  type VolumeProfileMode,
} from '../shared/lib/volumeProfileVisiblePreference';
import {
  CANDLE_INTERVALS,
  type CandleInterval,
  type ChartCandle,
  type CommissionRaw,
  type HoldingItem,
  type Order,
  type UsMarketCalendarRaw,
} from '../shared/types';

interface MarketPanelProps {
  symbol: string;
  stockName?: string;
  previousClose?: number;
  candles?: ChartCandle[];
  averagePrice?: number;
  candleInterval: CandleInterval;
  onCandleIntervalChange: (interval: CandleInterval) => void;
  candlesLoading?: boolean;
  candlesLoadingOlder?: boolean;
  candlesError?: string | null;
  hasMoreHistory?: boolean;
  onLoadOlderCandles?: () => void;
  warnings?: string[];
  currentPrice?: number;
  currency?: string;
  holding?: HoldingItem;
  holdingProfitLossRate?: number;
  targetProfitRatePercent?: number;
  usMarketCalendar?: UsMarketCalendarRaw | null;
  usMarketCalendarError?: string | null;
  usMarketCalendarLoading?: boolean;
  openOrders?: Order[];
  /** 펜슬로 주문 라인 드래그 → 지정가 정정(취소 후 재주문). */
  onReviseOrder?: (order: { orderId?: string; side: 'BUY' | 'SELL'; quantity?: number; price: number }, newPrice: number) => void;
  buyingPower?: number;
  commissions?: CommissionRaw[];
  realtimePollingForced?: boolean;
  onRealtimePollingForcedChange?: (forced: boolean) => void;
  /** 모바일 주문 탭 차트↔호가 전환 — 지정 시 차트 헤더에 토글 버튼을 표시. */
  orderBookToggle?: { open: boolean; onToggle: () => void };
}

export function MarketPanel({
  symbol,
  stockName,
  previousClose,
  candles = [],
  averagePrice,
  candleInterval,
  onCandleIntervalChange,
  candlesLoading,
  candlesLoadingOlder,
  candlesError,
  hasMoreHistory,
  onLoadOlderCandles,
  warnings = [],
  currentPrice,
  currency = 'USD',
  holding,
  holdingProfitLossRate,
  targetProfitRatePercent = 3,
  usMarketCalendar,
  usMarketCalendarError,
  usMarketCalendarLoading,
  openOrders = [],
  commissions = [],
  realtimePollingForced = false,
  onRealtimePollingForcedChange,
  orderBookToggle,
  onReviseOrder,
}: MarketPanelProps) {
  const tradeHalt = useTradeHalt(symbol);
  // 현재 종목의 미체결 지정가 주문 — 차트에 평단선처럼 점선 가격선으로 표시.
  const chartOpenOrderLines = useMemo(
    () =>
      openOrders
        .filter(
          (o) =>
            o.symbol.toUpperCase() === symbol.toUpperCase() &&
            o.orderType === 'LIMIT' &&
            (o.price ?? 0) > 0
        )
        .map((o) => ({ side: o.side, price: o.price as number, quantity: o.quantity, orderId: o.orderId })),
    [openOrders, symbol]
  );
  const [bollingerVisible, setBollingerVisible] = useState(getStoredBollingerVisible);

  const handleBollingerVisibleChange = (visible: boolean) => {
    setBollingerVisible(visible);
    setStoredBollingerVisible(visible);
  };

  const [supertrendVisible, setSupertrendVisible] = useState(getStoredSupertrendVisible);
  const handleSupertrendVisibleChange = (visible: boolean) => {
    setSupertrendVisible(visible);
    setStoredSupertrendVisible(visible);
  };

  const [volumeProfileVisible, setVolumeProfileVisible] = useState(getStoredVolumeProfileVisible);
  const handleVolumeProfileVisibleChange = (visible: boolean) => {
    setVolumeProfileVisible(visible);
    setStoredVolumeProfileVisible(visible);
  };

  const [volumeProfileBins, setVolumeProfileBins] = useState(getStoredVolumeProfileBins);
  const handleVolumeProfileBinsChange = (bins: number) => {
    setVolumeProfileBins(bins);
    setStoredVolumeProfileBins(bins);
  };

  const [volumeProfileMode, setVolumeProfileMode] = useState(getStoredVolumeProfileMode);
  const handleVolumeProfileModeChange = (mode: VolumeProfileMode) => {
    setVolumeProfileMode(mode);
    setStoredVolumeProfileMode(mode);
  };

  return (
    <section className="panel market-panel">
      {warnings.length > 0 && (
        <div className="warning-box">
          {warnings.map((warning) => (
            <p key={warning}>{warning}</p>
          ))}
        </div>
      )}

      <div className="chart-panel">
        <div className="chart-toolbar">
          <StockLabel symbol={symbol} name={stockName} as="heading" />
          <div className="chart-toolbar__controls">
            <ChartOptionsMenu
              realtimeForced={realtimePollingForced}
              onRealtimeForcedChange={onRealtimePollingForcedChange}
              bollingerVisible={bollingerVisible}
              onBollingerVisibleChange={handleBollingerVisibleChange}
              supertrendVisible={supertrendVisible}
              onSupertrendVisibleChange={handleSupertrendVisibleChange}
              volumeProfileVisible={volumeProfileVisible}
              onVolumeProfileVisibleChange={handleVolumeProfileVisibleChange}
              volumeProfileBins={volumeProfileBins}
              onVolumeProfileBinsChange={handleVolumeProfileBinsChange}
              volumeProfileMode={volumeProfileMode}
              onVolumeProfileModeChange={handleVolumeProfileModeChange}
            />
            {/* 넓은 화면(CSS 미디어쿼리)에서는 세그먼티드 컨트롤로 나열하고, 좁은 화면에서는 셀렉트를 쓴다. */}
            <SegmentedControl
              className="chart-interval-segmented"
              aria-label="봉 단위"
              options={CANDLE_INTERVALS}
              value={candleInterval}
              onChange={onCandleIntervalChange}
            />
            <select
              className="chart-interval"
              value={candleInterval}
              onChange={(e) => onCandleIntervalChange(e.target.value as CandleInterval)}
            >
              {CANDLE_INTERVALS.map((option) => (
                <option key={option.value} value={option.value}>
                  {option.label}
                </option>
              ))}
            </select>
            {orderBookToggle && (
              <Button
                size="sm"
                variant="ghost"
                className="chart-toggle-btn"
                onClick={orderBookToggle.onToggle}
              >
                {orderBookToggle.open ? '차트 보기' : '호가 보기'}
              </Button>
            )}
          </div>
        </div>

        <div className="chart-bleed">
          <Suspense
            fallback={
              <div className="chart-block chart-block--loading">
                <p className="chart-status hint">차트 불러오는 중…</p>
              </div>
            }
          >
            <CandleChart
              key={`${symbol}:${candleInterval}`}
              candles={candles}
              averagePrice={averagePrice}
              openOrderLines={chartOpenOrderLines}
              onReviseOrder={onReviseOrder}
              loading={candlesLoading}
              loadingOlder={candlesLoadingOlder}
              error={candlesError}
              fitKey={`${symbol}:${candleInterval}`}
              candleInterval={candleInterval}
              hasMoreHistory={hasMoreHistory}
              onLoadOlder={onLoadOlderCandles}
              showBollinger={bollingerVisible}
              showSupertrend={supertrendVisible}
              showVolumeProfile={volumeProfileVisible}
              volumeProfileMode={volumeProfileMode}
              volumeProfileBins={volumeProfileBins}
              currency={currency}
            />
          </Suspense>
        </div>
      </div>

      {/* 차트 아래: 지표·시장정보 (호가는 주문 컬럼의 별도 섹션으로 이동) */}
      <div className="market-panel__below">
        <div className="market-panel__below-info">
      {/* Indicators below the chart — 상세정보는 항상 펼침(접기 기능 제거) */}
      <div className="market-indicators">
        <div className="market-details-content is-expanded">
          <ChartMarketContextPanel
            currency={currency}
            marketCalendar={usMarketCalendar}
            calendarError={usMarketCalendarError}
            calendarLoading={usMarketCalendarLoading}
            candles={candles}
            candleInterval={candleInterval}
            currentPrice={currentPrice}
            previousClose={previousClose}
            holding={holding}
            profitLossRate={holdingProfitLossRate}
            targetProfitRatePercent={targetProfitRatePercent}
            commissions={commissions}
            warnings={warnings}
            halt={tradeHalt}
          />
          <EvidencePanel
            symbol={symbol}
            stockName={stockName}
            currentPrice={currentPrice}
            currency={currency}
          />
        </div>
      </div>
        </div>
      </div>

    </section>
  );
}
