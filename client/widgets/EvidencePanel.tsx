import { Fragment, useCallback, useMemo, useState } from 'react';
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
import {
  FLOW_NOTES,
  FLOW_WINDOWS,
  computeFlowMetrics,
  type FlowMetrics,
} from '../shared/lib/flows';
import { ROW_HELP, TERM_HELP, helpKeyOf, rowHelpKeyOf } from '../shared/lib/evidenceHelp';
import {
  getStoredEvidenceCollapsed,
  setStoredEvidenceCollapsed,
} from '../shared/lib/evidenceCollapsePreference';
import { formatMoney } from '../shared/lib/formatHoldings';
import { AiAnalysisPanel } from './AiAnalysisPanel';
import { unwrapResult } from '../shared/lib/parse';
import { Typography } from '../shared/ui/Typography';

/** 일봉은 하루 한 번 바뀌는 데이터라 갱신은 느려도 된다(현재가는 실시간 값으로 덧입힌다). */
const DAILY_CANDLE_POLL_MS = 60_000;
const DAILY_CANDLE_COUNT = 200;
/** 수급은 일 단위로 갱신되고 서버도 5분 캐시한다. */
const FLOWS_POLL_MS = 5 * 60_000;
/** 이 일수 미만이면 일부 지표를 계산할 수 없어 안내를 붙인다(60일 이평 등). */
const SHORT_HISTORY_DAYS = 60;

interface EvidencePanelProps {
  symbol?: string;
  stockName?: string;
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

const INVESTOR_LABEL = { individual: '개인', foreigner: '외국인', institution: '기관' } as const;
const INVESTOR_ORDER = ['individual', 'foreigner', 'institution'] as const;

const shares = (value: number) => `${Math.round(value).toLocaleString('ko-KR')}주`;
const signedShares = (value: number) => `${value > 0 ? '+' : ''}${shares(value)}`;
const shortDate = (date: string) => date.slice(5).replace('-', '/');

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

function buildFlowRows(f: FlowMetrics): EvidenceRow[] {
  const rows: EvidenceRow[] = [];

  if (f.investor) {
    const inv = f.investor;
    rows.push({
      key: 'flow-latest',
      label: `${shortDate(inv.latestDate)} 순매수${inv.latestComplete ? '' : '(잠정)'}`,
      chips: INVESTOR_ORDER.flatMap((key) => {
        const value = inv.latest[key];
        return value === undefined
          ? []
          : [
              {
                key: `inv-latest-${key}`,
                label: INVESTOR_LABEL[key],
                value: signedShares(value),
                sign: value,
                title: FLOW_NOTES.investor,
              },
            ];
      }),
    });
    // 기록이 짧아 5일·20일 창이 같은 데이터를 가리키면(신규 상장 등) 한 번만 보여준다.
    let lastInvestorDays = 0;
    for (const window of FLOW_WINDOWS) {
      const cum = inv.cumulative[window];
      if (!cum || cum.days === lastInvestorDays) continue;
      lastInvestorDays = cum.days;
      rows.push({
        key: `flow-cum-${window}`,
        label: `${cum.days}일 누적`,
        chips: INVESTOR_ORDER.map((key) => ({
          key: `inv-cum-${window}-${key}`,
          label: INVESTOR_LABEL[key],
          value: signedShares(cum.net[key]),
          sign: cum.net[key],
          title: FLOW_NOTES.investor,
        })),
      });
    }
    if (inv.foreignerHolding) {
      const fh = inv.foreignerHolding;
      rows.push({
        key: 'flow-foreigner-holding',
        label: '외국인 보유',
        chips: [
          { key: 'fh-rate', label: `보유율(${shortDate(fh.date)})`, value: pct(fh.rate), title: FLOW_NOTES.foreigner },
          ...(fh.exhaustion !== undefined
            ? [{ key: 'fh-exh', label: '한도소진율', value: pct(fh.exhaustion), title: FLOW_NOTES.foreigner }]
            : []),
        ],
      });
    }
  }

  if (f.program) {
    const pg = f.program;
    const chips: EvidenceChip[] = [];
    if (pg.latestArbitrage !== undefined) {
      chips.push({
        key: 'pg-arb',
        label: `차익 ${shortDate(pg.latestDate)}`,
        value: signedShares(pg.latestArbitrage),
        sign: pg.latestArbitrage,
        title: FLOW_NOTES.program,
      });
    }
    if (pg.latestNonArbitrage !== undefined) {
      chips.push({
        key: 'pg-non',
        label: `비차익 ${shortDate(pg.latestDate)}`,
        value: signedShares(pg.latestNonArbitrage),
        sign: pg.latestNonArbitrage,
        title: FLOW_NOTES.program,
      });
    }
    let lastProgramDays = 0;
    for (const window of FLOW_WINDOWS) {
      const cum = pg.cumulative[window];
      if (cum && cum.days !== lastProgramDays) {
        lastProgramDays = cum.days;
        chips.push({
          key: `pg-cum-${window}`,
          label: `${cum.days}일 누적`,
          value: signedShares(cum.net),
          sign: cum.net,
          title: FLOW_NOTES.program,
        });
      }
    }
    if (chips.length > 0) rows.push({ key: 'flow-program', label: '프로그램매매', chips });
  }

  if (f.shortSelling) {
    const ss = f.shortSelling;
    const chips: EvidenceChip[] = [];
    if (ss.latestRate !== undefined) {
      chips.push({
        key: 'ss-latest',
        label: `비중 ${shortDate(ss.latestDate)}`,
        value: pct(ss.latestRate),
        title: FLOW_NOTES.short,
      });
    }
    chips.push({
      key: 'ss-volume',
      label: '거래량',
      value: shares(ss.latestVolume),
      title: FLOW_NOTES.short,
    });
    let lastShortDays = 0;
    for (const window of FLOW_WINDOWS) {
      const avg = ss.averageRate[window];
      if (avg && avg.days !== lastShortDays) {
        lastShortDays = avg.days;
        chips.push({
          key: `ss-avg-${window}`,
          label: `${avg.days}일 평균`,
          value: pct(avg.rate),
          title: FLOW_NOTES.short,
        });
      }
    }
    rows.push({ key: 'flow-short', label: '공매도', chips });
  }

  const creditChips: EvidenceChip[] = [];
  if (f.credit) {
    const c = f.credit;
    if (c.marginBalanceRate !== undefined) {
      creditChips.push({
        key: 'cr-rate',
        label: `신용융자 잔고비율(${shortDate(c.latestDate)})`,
        value: pct(c.marginBalanceRate),
        title: FLOW_NOTES.credit,
      });
    }
    if (c.marginBalanceChange !== undefined) {
      creditChips.push({
        key: 'cr-chg',
        label: '전일 대비',
        value: signedShares(c.marginBalanceChange),
        sign: c.marginBalanceChange,
        title: FLOW_NOTES.credit,
      });
    }
    if (c.stockLoanBalanceQuantity !== undefined && c.stockLoanBalanceQuantity > 0) {
      creditChips.push({
        key: 'cr-loan',
        label: '신용대주 잔고',
        value: shares(c.stockLoanBalanceQuantity),
        title: FLOW_NOTES.credit,
      });
    }
  }
  if (creditChips.length > 0) rows.push({ key: 'flow-credit', label: '신용거래', chips: creditChips });

  if (f.lending) {
    const l = f.lending;
    const chips: EvidenceChip[] = [
      {
        key: 'ld-bal',
        label: `대차 잔고(${shortDate(l.latestDate)})`,
        value: shares(l.balanceQuantity),
        title: FLOW_NOTES.lending,
      },
      {
        key: 'ld-net',
        label: '당일 순증',
        value: signedShares(l.latestNet),
        sign: l.latestNet,
        title: FLOW_NOTES.lending,
      },
    ];
    if (l.balanceChange5 !== undefined) {
      chips.push({
        key: 'ld-chg5',
        label: '5일 전 대비',
        value: signedShares(l.balanceChange5),
        sign: l.balanceChange5,
        title: FLOW_NOTES.lending,
      });
    }
    rows.push({ key: 'flow-lending', label: '대차거래', chips });
  }

  return rows;
}

interface ChipRowsProps {
  rows: EvidenceRow[];
  openRows: ReadonlySet<string>;
  onToggleHelp: (rowKey: string) => void;
}

function ChipRows({ rows, openRows, onToggleHelp }: ChipRowsProps) {
  return (
    <>
      {rows.map((row) => {
        const open = openRows.has(row.key);
        const summary = ROW_HELP[rowHelpKeyOf(row.key)];
        // 같은 설명으로 묶이는 칩(기간별 수익률 등)은 한 번만 설명한다.
        const terms = [...new Set(row.chips.map((chip) => helpKeyOf(chip.key)))].flatMap(
          (key) => TERM_HELP[key] ?? []
        );
        return (
          <Fragment key={row.key}>
            <div className="market-context__row">
              <span className="market-context__row-label evidence-row-label">
                <Typography size={12} as="span">{row.label}</Typography>
                {(summary || terms.length > 0) && (
                  <button
                    type="button"
                    className={`evidence-help-btn${open ? ' is-open' : ''}`}
                    aria-expanded={open}
                    aria-label={`${row.label} 용어 설명 ${open ? '닫기' : '보기'}`}
                    title="이 수치가 무엇인지 설명 보기"
                    onClick={() => onToggleHelp(row.key)}
                  >
                    ?
                  </button>
                )}
              </span>
              <div className="market-context__metrics">
                {row.chips.map((chip) => (
                  <span
                    className="market-context__metric"
                    key={chip.key}
                    title={TERM_HELP[helpKeyOf(chip.key)]?.desc ?? chip.title}
                  >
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
            {open && (
              <div className="evidence-help" role="note">
                {summary && <p className="evidence-help__summary">{summary}</p>}
                <dl className="evidence-help__terms">
                  {terms.map((t) => (
                    <div className="evidence-help__term" key={t.term}>
                      <dt>{t.term}</dt>
                      <dd>{t.desc}</dd>
                    </div>
                  ))}
                </dl>
              </div>
            )}
          </Fragment>
        );
      })}
    </>
  );
}

/**
 * 판단 근거 패널 — 토스 일봉 데이터에서 계산한 객관 지표를 보여준다.
 * 매수·매도 신호나 평가는 표시하지 않는다(값과 정의만). 색은 부호(상승 빨강/하락 파랑) 표기뿐.
 */
export function EvidencePanel({ symbol, stockName, currentPrice, currency }: EvidencePanelProps) {
  // 접으면 일봉·수급 조회도 멈춘다(차트 영역을 넓게 쓰려는 용도). 접힘 상태는 저장해 둔다.
  const [collapsed, setCollapsed] = useState(getStoredEvidenceCollapsed);
  const toggleCollapsed = () =>
    setCollapsed((prev) => {
      setStoredEvidenceCollapsed(!prev);
      return !prev;
    });
  const fetcher = useCallback(async () => {
    if (!symbol) return null;
    const page = unwrapResult(await api.getCandles(symbol, '1d', DAILY_CANDLE_COUNT));
    return mapApiCandles(page.candles);
  }, [symbol]);

  const { data: dailyCandles, error } = usePolling({
    fetcher,
    intervalMs: DAILY_CANDLE_POLL_MS,
    enabled: Boolean(symbol) && !collapsed,
    resetKey: `evidence:${symbol ?? ''}`,
  });

  // 국내 종목 전용 수급(투자자별·프로그램·공매도·신용·대차). 미국 종목은 호출하지 않는다.
  const isKr = currency === 'KRW';
  const flowsFetcher = useCallback(async () => {
    if (!symbol) return null;
    return unwrapResult(await api.getStockFlows(symbol));
  }, [symbol]);
  const { data: rawFlows, error: flowsError } = usePolling({
    fetcher: flowsFetcher,
    intervalMs: FLOWS_POLL_MS,
    enabled: Boolean(symbol) && isKr && !collapsed,
    resetKey: `flows:${symbol ?? ''}`,
  });
  // AI 분석에 넘기는 스냅샷 — 이 패널이 보여주는 계산값 그대로(계정·보유 정보는 포함하지 않는다).
  const aiSnapshot = useMemo(() => {
    if (!symbol || !dailyCandles) return undefined;
    const indicators = computeEvidenceMetrics(dailyCandles, currentPrice);
    if (!indicators) return undefined;
    return {
      symbol,
      currency,
      currentPrice,
      indicators,
      flows: isKr && rawFlows ? computeFlowMetrics(rawFlows) : undefined,
    };
  }, [symbol, dailyCandles, currentPrice, currency, isKr, rawFlows]);

  const flowRows = useMemo(
    () => (isKr && rawFlows ? buildFlowRows(computeFlowMetrics(rawFlows)) : []),
    [isKr, rawFlows]
  );

  // 용어 설명을 펼친 행. 헤더 버튼으로 전체 펼치기/접기.
  const [openRows, setOpenRows] = useState<ReadonlySet<string>>(() => new Set());

  const metrics = useMemo(
    () => (dailyCandles ? computeEvidenceMetrics(dailyCandles, currentPrice) : undefined),
    [dailyCandles, currentPrice]
  );
  const rows = useMemo(() => (metrics ? buildRows(metrics, currency) : []), [metrics, currency]);

  if (!symbol) return null;

  const allRowKeys = [...rows, ...flowRows].map((row) => row.key);
  const toggleHelp = (rowKey: string) =>
    setOpenRows((prev) => {
      const next = new Set(prev);
      if (next.has(rowKey)) next.delete(rowKey);
      else next.add(rowKey);
      return next;
    });
  const anyOpen = allRowKeys.some((key) => openRows.has(key));
  const toggleAllHelp = () => setOpenRows(anyOpen ? new Set() : new Set(allRowKeys));

  const collapseButton = (
    <button
      type="button"
      className="evidence-collapse-btn"
      aria-expanded={!collapsed}
      aria-label={collapsed ? '판단 근거 펼치기' : '판단 근거 접기'}
      onClick={toggleCollapsed}
    >
      <span className="evidence-collapse-btn__icon" aria-hidden="true">{collapsed ? '▸' : '▾'}</span>
      <Typography size={12} as="span" className="evidence-panel__title">판단 근거</Typography>
    </button>
  );

  if (collapsed) {
    return (
      <div className="market-context evidence-panel evidence-panel--collapsed" aria-label="판단 근거">
        <div className="evidence-panel__header">{collapseButton}</div>
      </div>
    );
  }

  return (
    <div className="market-context evidence-panel" aria-label="판단 근거">
      <div className="evidence-panel__header">
        {collapseButton}
        <Typography size={12} className="evidence-panel__note">
          {metrics ? `일봉 ${metrics.sampleDays}일 기준 · ` : ''}참고용 계산값이며 매매 신호가 아닙니다
        </Typography>
        <button
          type="button"
          className="evidence-help-all"
          aria-pressed={anyOpen}
          onClick={toggleAllHelp}
        >
          {anyOpen ? '용어 설명 접기' : '? 용어 설명 보기'}
        </button>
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

      <ChipRows rows={rows} openRows={openRows} onToggleHelp={toggleHelp} />

      {isKr && (
        <>
          <div className="evidence-panel__header evidence-panel__header--sub">
            <Typography size={12} className="evidence-panel__title">수급</Typography>
            <Typography size={12} className="evidence-panel__note">
              단위 주 · KRX·NXT 통합(프로그램매매는 KRX만) · 당일은 잠정치일 수 있음
            </Typography>
          </div>
          {flowRows.length === 0 && (
            <Typography size={12} className="hint">
              {flowsError
                ? '수급 데이터를 불러오지 못했습니다.'
                : rawFlows
                  ? '수급 데이터가 아직 없습니다.'
                  : '수급 데이터 불러오는 중…'}
            </Typography>
          )}
          <ChipRows rows={flowRows} openRows={openRows} onToggleHelp={toggleHelp} />
        </>
      )}

      <AiAnalysisPanel symbol={symbol} stockName={stockName} snapshot={aiSnapshot} />
    </div>
  );
}
