import { useCallback, useMemo } from 'react';
import { api } from '../shared/api/client';
import { usePolling } from '../shared/hooks/usePolling';
import { mapApiCandles } from '../shared/lib/candles';
import {
  EVIDENCE_NOTES,
  MA_PERIODS,
  RETURN_PERIODS,
  computeEvidenceMetrics,
  type EvidenceMetrics,
} from '../shared/lib/evidence';
import { formatMoney } from '../shared/lib/formatHoldings';
import { unwrapResult } from '../shared/lib/parse';
import { Typography } from '../shared/ui/Typography';

/** 일봉은 하루 한 번 바뀌는 데이터라 갱신은 느려도 된다(현재가는 실시간 값으로 덧입힌다). */
const DAILY_CANDLE_POLL_MS = 60_000;
const DAILY_CANDLE_COUNT = 200;
/** 이 일수 미만이면 일부 지표를 계산할 수 없어 안내를 붙인다(60일 이평 등). */
const SHORT_HISTORY_DAYS = 60;

interface EvidencePanelProps {
  symbol?: string;
  currentPrice?: number;
  currency?: string;
}

interface EvidenceChip {
  key: string;
  label: string;
  value: string;
  /** 값의 부호(+/-)로 색을 칠할 때만 지정. 신호가 아니라 표기 관례(상승 빨강/하락 파랑). */
  sign?: number;
  title?: string;
}

interface EvidenceRow {
  key: string;
  label: string;
  chips: EvidenceChip[];
}

const pct = (value: number, digits = 2) => `${(value * 100).toFixed(digits)}%`;
const signedPct = (value: number, digits = 2) => `${value > 0 ? '+' : ''}${pct(value, digits)}`;

function buildRows(m: EvidenceMetrics, currency?: string): EvidenceRow[] {
  const rows: EvidenceRow[] = [];

  const returnChips = RETURN_PERIODS.flatMap((period) => {
    const value = m.returns[period];
    return value === undefined
      ? []
      : [
          {
            key: `ret-${period}`,
            label: `${period}일`,
            value: signedPct(value),
            sign: value,
            title: EVIDENCE_NOTES.returns,
          },
        ];
  });
  if (returnChips.length > 0) rows.push({ key: 'returns', label: '기간 수익률', chips: returnChips });

  if (m.range) {
    const r = m.range;
    rows.push({
      key: 'range',
      label: `${r.windowDays}일 구간`,
      chips: [
        { key: 'high', label: '고가', value: formatMoney(r.high, currency), title: EVIDENCE_NOTES.range },
        { key: 'low', label: '저가', value: formatMoney(r.low, currency), title: EVIDENCE_NOTES.range },
        {
          key: 'pos',
          label: '현재 위치',
          value: pct(r.position, 0),
          title: EVIDENCE_NOTES.range,
        },
        {
          key: 'from-high',
          label: '고점 대비',
          value: signedPct(r.fromHigh),
          sign: r.fromHigh,
          title: EVIDENCE_NOTES.range,
        },
        {
          key: 'from-low',
          label: '저점 대비',
          value: signedPct(r.fromLow),
          sign: r.fromLow,
          title: EVIDENCE_NOTES.range,
        },
      ],
    });
  }

  const maChips = MA_PERIODS.flatMap((period) => {
    const ma = m.movingAverages[period];
    return ma === undefined
      ? []
      : [
          {
            key: `ma-${period}`,
            label: `${period}일선`,
            value: `${formatMoney(ma.value, currency)} (${signedPct(ma.deviation)})`,
            sign: ma.deviation,
            title: EVIDENCE_NOTES.ma,
          },
        ];
  });
  if (maChips.length > 0) rows.push({ key: 'ma', label: '이동평균 이격', chips: maChips });

  const volChips: EvidenceChip[] = [];
  if (m.atrPercent !== undefined) {
    volChips.push({
      key: 'atr',
      label: 'ATR(14)',
      value: pct(m.atrPercent),
      title: EVIDENCE_NOTES.atr,
    });
  }
  if (m.dailyStdDev !== undefined) {
    volChips.push({
      key: 'sd',
      label: '일간 σ(20)',
      value: pct(m.dailyStdDev),
      title: EVIDENCE_NOTES.stdDev,
    });
  }
  if (m.maxDailyMove !== undefined) {
    volChips.push({
      key: 'max-move',
      label: '최대 일간 등락(20)',
      value: signedPct(m.maxDailyMove),
      sign: m.maxDailyMove,
      title: EVIDENCE_NOTES.maxMove,
    });
  }
  if (m.intradayRange !== undefined) {
    volChips.push({
      key: 'intraday',
      label: '당일 변동폭',
      value: pct(m.intradayRange),
      title: EVIDENCE_NOTES.intraday,
    });
  }
  if (m.gap !== undefined) {
    volChips.push({
      key: 'gap',
      label: '당일 갭',
      value: signedPct(m.gap),
      sign: m.gap,
      title: EVIDENCE_NOTES.gap,
    });
  }
  if (volChips.length > 0) rows.push({ key: 'volatility', label: '변동성', chips: volChips });

  const momentumChips: EvidenceChip[] = [];
  if (m.rsi14 !== undefined) {
    momentumChips.push({
      key: 'rsi',
      label: 'RSI(14)',
      value: m.rsi14.toFixed(1),
      title: EVIDENCE_NOTES.rsi,
    });
  }
  if (m.bollinger) {
    if (m.bollinger.percentB !== undefined) {
      momentumChips.push({
        key: 'pb',
        label: '볼린저 %B',
        value: m.bollinger.percentB.toFixed(2),
        title: EVIDENCE_NOTES.bollinger,
      });
    }
    momentumChips.push({
      key: 'bw',
      label: '밴드폭',
      value: pct(m.bollinger.bandwidth),
      title: EVIDENCE_NOTES.bollinger,
    });
  }
  if (m.streak !== 0) {
    momentumChips.push({
      key: 'streak',
      label: '연속',
      value: `${Math.abs(m.streak)}일 ${m.streak > 0 ? '상승' : '하락'}`,
      sign: m.streak,
      title: EVIDENCE_NOTES.streak,
    });
  }
  if (momentumChips.length > 0) rows.push({ key: 'momentum', label: '모멘텀·밴드', chips: momentumChips });

  const volumeChips: EvidenceChip[] = [];
  if (m.volumeRatio !== undefined) {
    volumeChips.push({
      key: 'vol-today',
      label: '당일(누적) / 20일 평균',
      value: `${m.volumeRatio.toFixed(2)}배`,
      title: EVIDENCE_NOTES.volume,
    });
  }
  if (m.prevVolumeRatio !== undefined) {
    volumeChips.push({
      key: 'vol-prev',
      label: '직전 거래일 / 20일 평균',
      value: `${m.prevVolumeRatio.toFixed(2)}배`,
      title: EVIDENCE_NOTES.volume,
    });
  }
  if (volumeChips.length > 0) rows.push({ key: 'volume', label: '거래량', chips: volumeChips });

  return rows;
}

/**
 * 판단 근거 패널 — 토스 일봉 데이터에서 계산한 객관 지표를 보여준다.
 * 매수·매도 신호나 평가는 표시하지 않는다(값과 정의만). 색은 부호(상승 빨강/하락 파랑) 표기뿐.
 */
export function EvidencePanel({ symbol, currentPrice, currency }: EvidencePanelProps) {
  const fetcher = useCallback(async () => {
    if (!symbol) return null;
    const page = unwrapResult(await api.getCandles(symbol, '1d', DAILY_CANDLE_COUNT));
    return mapApiCandles(page.candles);
  }, [symbol]);

  const { data: dailyCandles, error } = usePolling({
    fetcher,
    intervalMs: DAILY_CANDLE_POLL_MS,
    enabled: Boolean(symbol),
    resetKey: `evidence:${symbol ?? ''}`,
  });

  const metrics = useMemo(
    () => (dailyCandles ? computeEvidenceMetrics(dailyCandles, currentPrice) : undefined),
    [dailyCandles, currentPrice]
  );
  const rows = useMemo(() => (metrics ? buildRows(metrics, currency) : []), [metrics, currency]);

  if (!symbol) return null;

  return (
    <div className="market-context evidence-panel" aria-label="판단 근거">
      <div className="evidence-panel__header">
        <Typography size={12} className="evidence-panel__title">판단 근거</Typography>
        <Typography size={12} className="evidence-panel__note">
          {metrics ? `일봉 ${metrics.sampleDays}일 기준 · ` : ''}참고용 계산값이며 매매 신호가 아닙니다
        </Typography>
      </div>

      {!metrics && (
        <Typography size={12} className="hint">
          {error ? '일봉 데이터를 불러오지 못했습니다.' : '일봉 데이터 불러오는 중…'}
        </Typography>
      )}

      {metrics && metrics.sampleDays < SHORT_HISTORY_DAYS && (
        <Typography size={12} className="evidence-panel__short">
          거래 이력이 {metrics.sampleDays}일뿐이라 기간이 긴 지표는 계산되지 않았습니다.
        </Typography>
      )}

      {rows.map((row) => (
        <div className="market-context__row" key={row.key}>
          <Typography size={12} className="market-context__row-label">{row.label}</Typography>
          <div className="market-context__metrics">
            {row.chips.map((chip) => (
              <span className="market-context__metric" key={chip.key} title={chip.title}>
                <Typography size={12} className="market-context__metric-label">{chip.label}</Typography>
                <Typography
                  size={12}
                  className={`market-context__metric-value${
                    chip.sign === undefined || chip.sign === 0
                      ? ''
                      : chip.sign > 0
                        ? ' kr-profit'
                        : ' kr-loss'
                  }`}
                >
                  {chip.value}
                </Typography>
              </span>
            ))}
          </div>
        </div>
      ))}
    </div>
  );
}
