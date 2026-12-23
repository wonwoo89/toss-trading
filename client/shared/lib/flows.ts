/**
 * 국내 종목 수급 지표 — 토스 API 의 투자자별 매매·프로그램매매·공매도·신용거래·대차거래 일별 기록에서
 * 계산하는 순수 함수 모음. 평가·신호는 만들지 않고 합계·평균·증감 같은 정의가 분명한 값만 낸다.
 * 모든 기록은 최신순(index 0 = 가장 최근)으로 들어온다.
 */

type Num = string | number | null | undefined;

interface RawVolumes {
  buyVolume: Num;
  sellVolume: Num;
  netBuyVolume: Num;
}

export interface RawInvestorRecord {
  date: string;
  individual?: RawVolumes | null;
  foreigner?: RawVolumes | null;
  institution?: RawVolumes | null;
  otherCorporation?: RawVolumes | null;
  foreignerHolding?: { holdingQuantity: Num; limitQuantity: Num; holdingRate: Num } | null;
}

export interface RawProgramRecord {
  date: string;
  arbitrage?: RawVolumes | null;
  nonArbitrage?: RawVolumes | null;
}

export interface RawShortSellingRecord {
  date: string;
  shortSellingVolume: Num;
  shortSellingAmount: Num;
  shortSellingVolumeRate?: Num;
  shortSellingAmountRate?: Num;
}

interface RawCreditSide {
  newQuantity: Num;
  returnQuantity: Num;
  balanceQuantity: Num;
  balanceRate: Num;
  tradingRate: Num;
}

export interface RawCreditRecord {
  date: string;
  marginLoan?: RawCreditSide | null;
  stockLoan?: RawCreditSide | null;
}

export interface RawLendingRecord {
  date: string;
  executionQuantity: Num;
  repaymentQuantity: Num;
  balanceQuantity: Num;
  balanceAmount: Num;
}

export interface RawFlows {
  investor: RawInvestorRecord[] | null;
  program: RawProgramRecord[] | null;
  shortSelling: RawShortSellingRecord[] | null;
  credit: RawCreditRecord[] | null;
  lending: RawLendingRecord[] | null;
}

export const FLOW_WINDOWS = [5, 20] as const;
type FlowWindow = (typeof FLOW_WINDOWS)[number];

export type InvestorKey = 'individual' | 'foreigner' | 'institution';
export const INVESTOR_KEYS: readonly InvestorKey[] = ['individual', 'foreigner', 'institution'];

export interface InvestorNets {
  individual: number;
  foreigner: number;
  institution: number;
}

export interface FlowMetrics {
  investor?: {
    /** 가장 최근 기록 일자. */
    latestDate: string;
    /** 최근 기록에서 개인·외국인·기관 값이 모두 있는지(없으면 당일 잠정치). */
    latestComplete: boolean;
    /** 가장 최근 기록의 순매수(주). 값이 없는 투자자는 undefined. */
    latest: Partial<InvestorNets>;
    /** 개인·외국인·기관 값이 모두 있는 기록만으로 합산한 N거래일 누적 순매수(주). days = 실제 합산 일수. */
    cumulative: Partial<Record<FlowWindow, { net: InvestorNets; days: number }>>;
    /** 외국인 보유 현황 — 값이 있는 가장 최근 기록 기준. */
    foreignerHolding?: { date: string; rate: number; exhaustion?: number };
  };
  program?: {
    latestDate: string;
    latestArbitrage?: number;
    latestNonArbitrage?: number;
    /** 차익+비차익 순매수 합계의 N거래일 누적(주). */
    cumulative: Partial<Record<FlowWindow, { net: number; days: number }>>;
  };
  shortSelling?: {
    latestDate: string;
    latestVolume: number;
    latestAmount: number;
    /** 거래량 비중(소수). 기준 데이터가 없으면 undefined. */
    latestRate?: number;
    /** 최근 N거래일 비중 단순평균(비중이 있는 날만). */
    averageRate: Partial<Record<FlowWindow, { rate: number; days: number }>>;
  };
  credit?: {
    latestDate: string;
    marginBalanceQuantity?: number;
    marginBalanceRate?: number;
    /** 직전 기록 대비 신용융자 잔고 증감(주). */
    marginBalanceChange?: number;
    stockLoanBalanceQuantity?: number;
  };
  lending?: {
    latestDate: string;
    balanceQuantity: number;
    balanceAmount: number;
    /** 당일 순증 = 체결 - 상환(주). */
    latestNet: number;
    /** 5거래일 전 기록 대비 잔고 증감(주). 기록이 부족하면 undefined. */
    balanceChange5?: number;
  };
}

function num(value: Num): number | undefined {
  if (value === null || value === undefined || value === '') return undefined;
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : undefined;
}

function netOf(volumes: RawVolumes | null | undefined): number | undefined {
  if (!volumes) return undefined;
  const direct = num(volumes.netBuyVolume);
  if (direct !== undefined) return direct;
  const buy = num(volumes.buyVolume);
  const sell = num(volumes.sellVolume);
  return buy !== undefined && sell !== undefined ? buy - sell : undefined;
}

function sortNewestFirst<T extends { date: string }>(records: T[]): T[] {
  return [...records].sort((a, b) => (a.date < b.date ? 1 : a.date > b.date ? -1 : 0));
}

export function computeFlowMetrics(raw: RawFlows): FlowMetrics {
  const out: FlowMetrics = {};

  if (raw.investor && raw.investor.length > 0) {
    const records = sortNewestFirst(raw.investor);
    const latestRecord = records[0];
    const latest: Partial<InvestorNets> = {};
    for (const key of INVESTOR_KEYS) {
      const value = netOf(latestRecord[key]);
      if (value !== undefined) latest[key] = value;
    }

    // 누적 합산은 세 투자자 값이 모두 있는 기록만 쓴다(투자자마다 합산 기간이 달라지는 것을 막기 위해).
    const complete = records.flatMap((record) => {
      const individual = netOf(record.individual);
      const foreigner = netOf(record.foreigner);
      const institution = netOf(record.institution);
      return individual === undefined || foreigner === undefined || institution === undefined
        ? []
        : [{ individual, foreigner, institution }];
    });
    const cumulative: NonNullable<FlowMetrics['investor']>['cumulative'] = {};
    for (const window of FLOW_WINDOWS) {
      const slice = complete.slice(0, window);
      if (slice.length === 0) continue;
      cumulative[window] = {
        days: slice.length,
        net: {
          individual: slice.reduce((sum, r) => sum + r.individual, 0),
          foreigner: slice.reduce((sum, r) => sum + r.foreigner, 0),
          institution: slice.reduce((sum, r) => sum + r.institution, 0),
        },
      };
    }

    const holdingRecord = records.find((record) => num(record.foreignerHolding?.holdingRate) !== undefined);
    let foreignerHolding: NonNullable<FlowMetrics['investor']>['foreignerHolding'];
    if (holdingRecord?.foreignerHolding) {
      const holding = holdingRecord.foreignerHolding;
      const quantity = num(holding.holdingQuantity);
      const limit = num(holding.limitQuantity);
      foreignerHolding = {
        date: holdingRecord.date,
        rate: num(holding.holdingRate)!,
        exhaustion: quantity !== undefined && limit !== undefined && limit > 0 ? quantity / limit : undefined,
      };
    }

    out.investor = {
      latestDate: latestRecord.date,
      latestComplete: INVESTOR_KEYS.every((key) => latest[key] !== undefined),
      latest,
      cumulative,
      foreignerHolding,
    };
  }

  if (raw.program && raw.program.length > 0) {
    const records = sortNewestFirst(raw.program);
    const totalOf = (record: RawProgramRecord) => {
      const arbitrage = netOf(record.arbitrage);
      const nonArbitrage = netOf(record.nonArbitrage);
      return arbitrage === undefined || nonArbitrage === undefined ? undefined : arbitrage + nonArbitrage;
    };
    const cumulative: NonNullable<FlowMetrics['program']>['cumulative'] = {};
    for (const window of FLOW_WINDOWS) {
      const totals = records.slice(0, window).flatMap((record) => totalOf(record) ?? []);
      if (totals.length > 0) cumulative[window] = { days: totals.length, net: totals.reduce((a, b) => a + b, 0) };
    }
    out.program = {
      latestDate: records[0].date,
      latestArbitrage: netOf(records[0].arbitrage),
      latestNonArbitrage: netOf(records[0].nonArbitrage),
      cumulative,
    };
  }

  if (raw.shortSelling && raw.shortSelling.length > 0) {
    const records = sortNewestFirst(raw.shortSelling);
    const averageRate: NonNullable<FlowMetrics['shortSelling']>['averageRate'] = {};
    for (const window of FLOW_WINDOWS) {
      const rates = records.slice(0, window).flatMap((record) => num(record.shortSellingVolumeRate) ?? []);
      if (rates.length > 0) {
        averageRate[window] = { days: rates.length, rate: rates.reduce((a, b) => a + b, 0) / rates.length };
      }
    }
    out.shortSelling = {
      latestDate: records[0].date,
      latestVolume: num(records[0].shortSellingVolume) ?? 0,
      latestAmount: num(records[0].shortSellingAmount) ?? 0,
      latestRate: num(records[0].shortSellingVolumeRate),
      averageRate,
    };
  }

  if (raw.credit && raw.credit.length > 0) {
    const records = sortNewestFirst(raw.credit);
    const balance = (record: RawCreditRecord) => num(record.marginLoan?.balanceQuantity);
    const latestBalance = balance(records[0]);
    const prevBalance = records.length > 1 ? balance(records[1]) : undefined;
    out.credit = {
      latestDate: records[0].date,
      marginBalanceQuantity: latestBalance,
      marginBalanceRate: num(records[0].marginLoan?.balanceRate),
      marginBalanceChange:
        latestBalance !== undefined && prevBalance !== undefined ? latestBalance - prevBalance : undefined,
      stockLoanBalanceQuantity: num(records[0].stockLoan?.balanceQuantity),
    };
  }

  if (raw.lending && raw.lending.length > 0) {
    const records = sortNewestFirst(raw.lending);
    const latestBalance = num(records[0].balanceQuantity) ?? 0;
    const fiveBack = records.length > 5 ? num(records[5].balanceQuantity) : undefined;
    out.lending = {
      latestDate: records[0].date,
      balanceQuantity: latestBalance,
      balanceAmount: num(records[0].balanceAmount) ?? 0,
      latestNet: (num(records[0].executionQuantity) ?? 0) - (num(records[0].repaymentQuantity) ?? 0),
      balanceChange5: fiveBack !== undefined ? latestBalance - fiveBack : undefined,
    };
  }

  return out;
}

/** 지표 정의(툴팁용) — 해석이 아니라 계산식과 데이터 성격만 적는다. */
export const FLOW_NOTES = {
  investor:
    '투자자별 순매수 거래량(주, KRX·NXT 통합) = 매수-매도. 누적은 개인·외국인·기관 값이 모두 있는 거래일만 합산',
  foreigner: '등록외국인 기준. 보유율 = 상장주식수 대비 외국인 보유 주식 수, 한도소진율 = 보유 주식 수 / 보유 한도',
  program: '프로그램매매 순매수(주, KRX만 집계). 누적은 차익+비차익 합계',
  short: '공매도 거래량 / 해당 일자 전체 거래량(시간외 포함 누적). 평균은 비중이 있는 날의 단순평균',
  credit: '신용융자 잔고 = 돈을 빌려 매수한 미상환 주식 수. 잔고비율 = 상장주식수 대비. 하루 전 기준으로 반영',
  lending: '기관 간 대차 잔고(주·원). 순증 = 체결-상환. 일별 확정치는 당일 저녁 반영',
} as const;
