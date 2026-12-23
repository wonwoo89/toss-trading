const NUMBER_LOCALE = 'en-US';

export function formatUsd(value?: number) {
  if (value === undefined) return '—';
  return `$${value.toLocaleString(NUMBER_LOCALE, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
}

export function formatKrw(value?: number) {
  if (value === undefined) return '—';
  return `₩${Math.round(value).toLocaleString('ko-KR')}`;
}

/** 통화별 금액 포맷. KRW=정수 원(₩), 그 외=USD($, 소수 2자리). 기본 USD. */
export function formatMoney(value?: number, currency?: string) {
  return currency === 'KRW' ? formatKrw(value) : formatUsd(value);
}

/**
 * USD 단가 최대 소수 자릿수: $1 미만(저가주)만 4자리(서브-페니 정밀도 보존),
 * $1 이상은 2자리로 표기한다. 부호·통화와 무관하게 절대값 크기로 판정.
 */
export function usdMaxFractionDigits(value: number) {
  return Math.abs(value) < 1 ? 4 : 2;
}

/**
 * 단가(price) 포맷. 평가금액·손익 같은 '금액'이 아니라 현재가·평단가·호가 같은 '단가'에 사용.
 * USD=$1 미만만 2~4자리, $1 이상은 2자리. KRW=정수 원(₩). 기본 USD.
 */
export function formatPrice(value?: number, currency?: string) {
  if (value === undefined) return '—';
  if (currency === 'KRW') return formatKrw(value);
  return `$${value.toLocaleString(NUMBER_LOCALE, {
    minimumFractionDigits: 2,
    maximumFractionDigits: usdMaxFractionDigits(value),
  })}`;
}

/** 부호 포함 통화별 금액 포맷(손익 등). */
export function formatSignedMoney(value?: number, currency?: string) {
  if (value === undefined) return '—';
  if (currency === 'KRW') {
    const sign = value < 0 ? '-' : '+';
    return `${sign}₩${Math.abs(Math.round(value)).toLocaleString('ko-KR')}`;
  }
  return formatSignedUsd(value);
}

export function formatQuantity(value?: number) {
  if (value === undefined) return '—';

  const hasFraction = Math.abs(value % 1) > 0;
  return value.toLocaleString(NUMBER_LOCALE, {
    minimumFractionDigits: hasFraction ? 2 : 0,
    maximumFractionDigits: 4,
  });
}

export function formatSignedUsd(value?: number) {
  if (value === undefined) return '—';

  const formatted = Math.abs(value).toLocaleString(NUMBER_LOCALE, {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  });

  if (value > 0) return `+$${formatted}`;
  if (value < 0) return `-$${formatted}`;
  return `+$${formatted}`;
}

export function formatSignedPercent(rate?: number, amount?: number) {
  if (rate === undefined) return null;

  const direction = amount ?? rate;
  const sign = direction > 0 ? '+' : direction < 0 ? '-' : '+';
  const absRate = Math.abs(rate);
  const percent = absRate <= 1 ? absRate * 100 : absRate;

  return `${sign}${percent.toFixed(2)}%`;
}

export function formatProfitLoss(amount?: number, rate?: number, currency?: string) {
  if (amount === undefined && rate === undefined) return '—';

  const amountText = formatSignedMoney(amount, currency);
  const rateText = formatSignedPercent(rate, amount);

  return rateText ? `${amountText} (${rateText})` : amountText;
}

export function getKrProfitLossClass(value?: number) {
  if (value === undefined || value === 0) return undefined;
  return value > 0 ? 'kr-profit' : 'kr-loss';
}
