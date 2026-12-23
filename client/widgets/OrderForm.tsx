import { useEffect, useMemo, useRef, useState } from 'react';
import { StockHoldingSummary } from './StockHoldingSummary';
import { Button } from '../shared/ui/Button';
import { SegmentedControl } from '../shared/ui/SegmentedControl';
import { TextField } from '../shared/ui/TextField';
import { Typography } from '../shared/ui/Typography';
import { useToast } from '../app/providers/ToastContext';
import { buildBuyBreakEvenHint } from '../shared/lib/commissionBreakEven';
import {
  formatPrice,
  formatMoney,
  getKrProfitLossClass,
  usdMaxFractionDigits,
} from '../shared/lib/formatHoldings';
import { buildDayChangeMetric } from '../shared/lib/marketAnalytics';
import { getStoredPriceMode, setStoredPriceMode } from '../shared/lib/priceModePreference';
import {
  getStoredOrderEntryMode,
  getStoredProfitTargetRate,
  setStoredOrderEntryMode,
  setStoredProfitTargetRate,
  type OrderEntryMode,
} from '../shared/lib/orderEntryModePreference';
import { subscribeLimitPriceSelect } from '../shared/lib/limitPriceBus';
import {
  getStoredQuantityPercent,
  setStoredQuantityPercent,
} from '../shared/lib/quantityPercentPreference';
import {
  KR_HIGH_VALUE_ORDER_KRW,
  floorToTickForCurrency,
  tickSizeForCurrency,
} from '../shared/lib/priceTick';
import {
  calculateTakeProfitSellPrice,
  estimateNetSellProfit,
  getTakeProfitCostContext,
} from '../shared/lib/takeProfitSell';
import { formatOrderSuccessMessage } from '../shared/lib/formatOrderToast';
import type {
  CreateOrderPayload,
  HoldingItem,
  OrderSubmitOptions,
  OrderSubmitResult,
} from '../shared/types';

type PriceMode = 'limit' | 'current' | 'market';

const QUANTITY_PERCENTAGES = [1, 10, 25, 50, 100] as const;

/** 수익률 매도 빠른 선택지(평단 대비 %). */
const PROFIT_RATE_OPTIONS = [1, 3, 5, 10, 20] as const;

const PRICE_MODES = ['limit', 'current', 'market'] as const satisfies readonly PriceMode[];

interface OrderFormProps {
  symbol: string;
  currentPrice?: number;
  currency?: string;
  previousClose?: number;
  buyingPower?: number;
  sellableQuantity?: number;
  holdingQuantity?: number;
  holdingAveragePrice?: number;
  holdingMarketValue?: number;
  holdingProfitLoss?: number;
  holdingProfitLossRate?: number;
  commissionRatePercent?: number;
  /** 보유 스냅샷 — 매도 예상 실수익 계산의 비용(수수료·세금) 컨텍스트로 사용. */
  holding?: HoldingItem;
  /** 이 종목의 미체결 주문 수 — 전체 취소 버튼 노출 조건. */
  openOrderCount?: number;
  /** 이 종목의 미체결 주문 전체 취소(매수·매도 불문). 성공 건수를 반환. */
  onCancelAllOrders?: () => Promise<number>;
  onSubmit: (
    payload: CreateOrderPayload,
    options?: OrderSubmitOptions
  ) => Promise<OrderSubmitResult | void>;
}

function quantityFromPercent(available: number, percent: number) {
  if (percent >= 100) return Math.floor(available);
  return Math.floor(available * (percent / 100));
}

function getMaxBuyQuantity(buyingPower: number, unitPrice: number) {
  if (unitPrice <= 0) return 0;
  return Math.floor(buyingPower / unitPrice);
}

function formatOrderQuantity(value: number) {
  const rounded = Math.round(value * 10000) / 10000;
  return Number.isInteger(rounded) ? String(rounded) : String(rounded);
}

// 가격 입력칸용 값. 콤마 없이 $1 미만은 4자리·그 외 2자리까지, 불필요한 0 제거.
function priceInputValue(value: number, currency?: string) {
  if (currency === 'KRW') return String(Math.round(value));
  return String(Number(value.toFixed(usdMaxFractionDigits(value))));
}

// 숫자(소수) 입력 정제 — 숫자와 점 1개만 허용. 빈 값 허용(가격은 비우면 현재가 사용).
// type="number" 의 강제 변환/스피너 없이 자유 편집 + 소수 키보드(inputMode)를 쓰기 위함.
function sanitizeDecimalInput(raw: string, integerOnly = false) {
  if (integerOnly) return raw.replace(/[^0-9]/g, '');
  let s = raw.replace(/[^0-9.]/g, '');
  const dot = s.indexOf('.');
  if (dot !== -1) s = s.slice(0, dot + 1) + s.slice(dot + 1).replace(/\./g, '');
  return s;
}

function getOrderFormFocusables(form: HTMLFormElement) {
  const selector = [
    'button:not([disabled])',
    'input:not([disabled])',
    'select:not([disabled])',
    'textarea:not([disabled])',
  ].join(', ');

  return Array.from(form.querySelectorAll<HTMLElement>(selector)).filter(
    (element) => element.getClientRects().length > 0
  );
}

function isEditableInputFocused() {
  const active = document.activeElement;
  if (!(active instanceof HTMLElement)) return false;
  if (active.isContentEditable) return true;

  const tag = active.tagName;
  return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT';
}

function getQuantityPercentFromKey(event: KeyboardEvent) {
  const match = event.code.match(/^(?:Digit|Numpad)([1-5])$/);
  if (!match) return undefined;
  return QUANTITY_PERCENTAGES[Number(match[1]) - 1];
}

function getAvailablePriceModes(currentPrice?: number) {
  return PRICE_MODES.filter((mode) => mode !== 'current' || currentPrice !== undefined);
}

function getAdjacentPriceMode(current: PriceMode, direction: 1 | -1, currentPrice?: number) {
  const available = getAvailablePriceModes(currentPrice);
  if (available.length === 0) return current;

  const currentIndex = available.indexOf(current);
  const safeIndex = currentIndex === -1 ? 0 : currentIndex;
  return available[(safeIndex + direction + available.length) % available.length];
}

function focusNextOrderFormField(form: HTMLFormElement, reverse: boolean) {
  const focusables = getOrderFormFocusables(form);
  if (focusables.length === 0) return;

  const activeElement = document.activeElement;
  const currentIndex = focusables.findIndex((element) => element === activeElement);

  if (reverse) {
    const nextIndex = currentIndex <= 0 ? focusables.length - 1 : currentIndex - 1;
    focusables[nextIndex].focus();
    return;
  }

  const nextIndex =
    currentIndex === -1 || currentIndex >= focusables.length - 1 ? 0 : currentIndex + 1;
  focusables[nextIndex].focus();
}

export function OrderForm({
  symbol,
  currentPrice,
  currency = 'USD',
  previousClose,
  buyingPower,
  sellableQuantity,
  holdingQuantity,
  holdingAveragePrice,
  holdingMarketValue,
  holdingProfitLoss,
  holdingProfitLossRate,
  commissionRatePercent = 0.015,
  holding,
  openOrderCount = 0,
  onCancelAllOrders,
  onSubmit,
}: OrderFormProps) {
  // 주문은 미국(USD)·국내(KRW) 종목만 지원. 그 외 통화는 조회 전용(주문 UI 숨김).
  const isKrw = currency === 'KRW';
  const [side, setSide] = useState<'BUY' | 'SELL'>('BUY');
  const pendingSideRef = useRef<'BUY' | 'SELL' | null>(null);
  // 제출 직전 결정된 주문 수량(사이드별 %기준). 설정돼 있으면 handleSubmit 이 이 값을 우선 사용.
  const pendingQuantityRef = useRef<number | null>(null);
  // 금액(시장가) 모드 '전액 매도' 플래그 — 설정되면 금액과 무관하게 보유 전량 시장가 매도.
  const sellAllRef = useRef(false);
  const [priceMode, setPriceMode] = useState<PriceMode>(getStoredPriceMode);
  const [quantity, setQuantity] = useState('');
  // 마지막 선택한 수량 비율을 기억(영속) → 종목 전환·재접속 후에도 미리 선택돼 1탭 주문 가능.
  const [selectedQuantityPercent, setSelectedQuantityPercent] = useState<number | undefined>(
    getStoredQuantityPercent
  );
  const [price, setPrice] = useState('');
  const [orderAmount, setOrderAmount] = useState('');
  // 주문 방식(가격/수익률/금액)은 영속 — 종목 전환(key 리마운트)·새로고침에도 마지막 선택 유지.
  const [storedEntryMode, setOrderEntryMode] = useState<OrderEntryMode>(getStoredOrderEntryMode);
  // 금액 주문은 미국 시장가 전용 — 국내 종목에서는 저장값이 '금액'이어도 '가격'으로 취급한다
  // (저장값은 유지해 미국 종목에서 그대로 복원).
  const orderEntryMode: OrderEntryMode =
    isKrw && storedEntryMode === 'amount' ? 'price' : storedEntryMode;
  const useAmountOrder = orderEntryMode === 'amount';
  const useProfitOrder = orderEntryMode === 'profit';
  // 목표 수익률(평단 대비 %) — 수익률 매도 지정가 자동 계산에 사용.
  const [profitRate, setProfitRate] = useState(() => String(getStoredProfitTargetRate()));
  const [submitting, setSubmitting] = useState(false);
  const [cancelingAll, setCancelingAll] = useState(false);
  const { showToast } = useToast();
  const formRef = useRef<HTMLFormElement>(null);
  const limitPriceManualRef = useRef(false);

  const isOrderable = currency === 'USD' || isKrw;
  const currencyRef = useRef(currency);
  currencyRef.current = currency;

  // Reset form state when symbol changes (for navigation without full reload)
  // This ensures inputs are fresh for the new symbol's data
  useEffect(() => {
    if (symbol) {
      setQuantity('');
      // 수량 비율은 리셋하지 않고 저장된 선택을 유지(빠른 주문). 직접 입력 수량만 비운다.
      setSelectedQuantityPercent(getStoredQuantityPercent());
      setPrice('');
      setOrderAmount('');
      limitPriceManualRef.current = false;
      // Keep current side or reset to 'BUY' if preferred; current keeps user choice
    }
  }, [symbol]);

  // 전일대비 당일 변동(주문폼 최상단 시세 블록). 색상은 KR 관례(상승 빨강/하락 파랑).
  const dayChange = useMemo(
    () => buildDayChangeMetric(previousClose, currentPrice, currency),
    [previousClose, currentPrice, currency]
  );
  const dayChangeDiff =
    previousClose !== undefined && previousClose > 0 && currentPrice !== undefined
      ? currentPrice - previousClose
      : undefined;

  const isPriceInputDisabled = priceMode === 'current' || priceMode === 'market';

  // 목표 수익률(%) 파싱값 — 0 이하·비정상 입력은 무효.
  const profitRateNumber = useMemo(() => {
    const n = Number(profitRate);
    return Number.isFinite(n) && n > 0 ? n : undefined;
  }, [profitRate]);

  // 가격 모드에서 사용자가 정한 기준가(지정가 입력값/현재가).
  const manualOrderPrice = priceMode === 'limit' ? Number(price) || currentPrice : currentPrice;

  // 매수 여력은 수익률(매도 전용) 모드에서도 현재가 기준으로 계산한다.
  const effectiveBuyPrice = useProfitOrder ? currentPrice : manualOrderPrice;

  const maxBuyQuantity = useMemo(() => {
    if (buyingPower === undefined || buyingPower <= 0) return undefined;
    if (effectiveBuyPrice === undefined || effectiveBuyPrice <= 0) return undefined;
    return getMaxBuyQuantity(buyingPower, effectiveBuyPrice);
  }, [buyingPower, effectiveBuyPrice]);

  const effectiveSellableQuantity = sellableQuantity ?? holdingQuantity ?? undefined;

  // "불러오는 중" 은 데이터 도착 전 전용.
  // capacity (buyingPower+currentPrice 또는 sellable) 가 하나라도 오면 loading 벗어나서
  // 실제 계산(또는 '—')을 표시.
  const buyCapacityReady = currentPrice !== undefined && currentPrice > 0 && buyingPower !== undefined;
  const sellCapacityReady = effectiveSellableQuantity !== undefined;

  // 손익분기는 가격·수수료만으로 결정되므로 side(매수/매도)와 무관하게 항상 계산해 노출한다.
  const buyBreakEvenHint = useMemo(() => {
    if (effectiveBuyPrice === undefined || effectiveBuyPrice <= 0) {
      return undefined;
    }
    return buildBuyBreakEvenHint(effectiveBuyPrice, commissionRatePercent, currency);
  }, [commissionRatePercent, effectiveBuyPrice, currency]);

  // 직접 입력값(수량·가격)으로 실행. 자동매매 실행 중에도 수동 주문은 허용된다(안내만).
  const executeManual = (intendedSide: 'BUY' | 'SELL') => {
    if (submitting) return;
    // 선택된 %를 실행하려는 사이드 기준으로 환산해 주문 수량 결정
    // (매수=주문가능 금액 기준, 매도=보유 수량 기준). 직접 입력 수량은 effectiveQuantity 로 폴백.
    pendingQuantityRef.current =
      intendedSide === 'BUY' ? (buyQuantityForPercent ?? null) : (sellQuantityForPercent ?? null);
    setSide(intendedSide);
    pendingSideRef.current = intendedSide;
    formRef.current?.requestSubmit();
  };

  // 금액(시장가) 모드 전용 '전액 매도' — 입력 금액과 무관하게 보유 전량을 시장가로 매도.
  const executeSellAll = () => {
    if (submitting) return;
    sellAllRef.current = true;
    setSide('SELL');
    pendingSideRef.current = 'SELL';
    formRef.current?.requestSubmit();
  };

  // 이 종목 미체결 전체 취소 — 자산 탭을 오가지 않고 주문폼에서 바로 정리.
  const handleCancelAllOrders = async () => {
    if (!onCancelAllOrders || cancelingAll || openOrderCount === 0) return;
    setCancelingAll(true);
    try {
      const count = await onCancelAllOrders();
      showToast(count > 0 ? `미체결 ${count}건을 취소했습니다.` : '취소할 주문이 없습니다.', 'success');
    } catch (error) {
      showToast(error instanceof Error ? error.message : '주문 취소에 실패했습니다.', 'error');
    } finally {
      setCancelingAll(false);
    }
  };

  // 키보드 단축키(A/S)에서 최신 executeManual 을 호출하기 위한 ref (keydown effect 는 빈 deps).
  const executeManualRef = useRef(executeManual);
  executeManualRef.current = executeManual;

  const shortcutStateRef = useRef({
    side,
    quantity,
    sellableQuantity,
    effectiveSellableQuantity,
    maxBuyQuantity,
    orderEntryMode,
    submitting,
    priceMode,
    currentPrice,
  });

  shortcutStateRef.current = {
    side,
    quantity,
    sellableQuantity,
    effectiveSellableQuantity,
    maxBuyQuantity,
    orderEntryMode,
    submitting,
    priceMode,
    currentPrice,
  };

  // 커스텀 폼 수량은 사용자가 입력한 값만 사용한다.
  const effectiveQuantity = useMemo(() => {
    const parsed = Number(quantity);
    return Number.isFinite(parsed) && parsed > 0 ? parsed : undefined;
  }, [quantity]);

  // % 선택 시 예상 수량 — 매수는 주문가능 금액(maxBuyQuantity), 매도는 보유수량(effectiveSellableQuantity) 기준.
  const buyQuantityForPercent = useMemo(() => {
    if (selectedQuantityPercent === undefined || maxBuyQuantity === undefined || maxBuyQuantity <= 0) {
      return undefined;
    }
    const qty = quantityFromPercent(maxBuyQuantity, selectedQuantityPercent);
    return qty > 0 ? qty : undefined;
  }, [selectedQuantityPercent, maxBuyQuantity]);

  const sellQuantityForPercent = useMemo(() => {
    const sellable =
      effectiveSellableQuantity !== undefined ? Math.floor(effectiveSellableQuantity) : undefined;
    if (selectedQuantityPercent === undefined || sellable === undefined || sellable <= 0) {
      return undefined;
    }
    const qty = quantityFromPercent(sellable, selectedQuantityPercent);
    return qty > 0 ? qty : undefined;
  }, [selectedQuantityPercent, effectiveSellableQuantity]);

  // 예상 표시 수량 — % 선택값이 없으면 직접 입력 수량으로 폴백(예상 금액과 동일 기준).
  const buyDisplayQuantity = buyQuantityForPercent ?? effectiveQuantity;
  const sellDisplayQuantity = sellQuantityForPercent ?? effectiveQuantity;

  // 매수 후 예상 평단 — (보유수량×평단 + 매수수량×매수가) / 합산 수량.
  // 체결가는 알 수 없으므로 지정가(또는 현재가) 기준 예상치. 기존 보유가 있을 때만 의미가 있어 노출.
  const projectedBuyAverage = useMemo(() => {
    if (holdingQuantity === undefined || holdingQuantity <= 0) return undefined;
    if (holdingAveragePrice === undefined || holdingAveragePrice <= 0) return undefined;
    const qty = buyQuantityForPercent ?? effectiveQuantity;
    const px = effectiveBuyPrice;
    if (qty === undefined || qty <= 0 || px === undefined || px <= 0) return undefined;
    return (holdingQuantity * holdingAveragePrice + qty * px) / (holdingQuantity + qty);
  }, [holdingQuantity, holdingAveragePrice, buyQuantityForPercent, effectiveQuantity, effectiveBuyPrice]);

  // 수익률 매도 지정가 — 평단·목표 실수익률에 비용(수수료·제세금)을 반영해 역산.
  // (매수 후 익절 매도와 동일 계산 — 체결 시 실수익이 목표 % 이상이 되는 최소가)
  const targetSellPrice = useMemo(() => {
    if (!useProfitOrder) return undefined;
    if (holdingAveragePrice === undefined || holdingAveragePrice <= 0) return undefined;
    if (profitRateNumber === undefined) return undefined;
    // 수량 미선택 시 보유 전량 기준(비용 비율은 수량에 거의 불변).
    const qty =
      sellQuantityForPercent ??
      effectiveQuantity ??
      effectiveSellableQuantity ??
      holdingQuantity ??
      1;
    if (!(qty > 0)) return undefined;
    return calculateTakeProfitSellPrice(
      holdingAveragePrice,
      qty,
      profitRateNumber,
      getTakeProfitCostContext(holding),
      commissionRatePercent,
      currency
    );
  }, [
    currency,
    useProfitOrder,
    holdingAveragePrice,
    profitRateNumber,
    sellQuantityForPercent,
    effectiveQuantity,
    effectiveSellableQuantity,
    holdingQuantity,
    holding,
    commissionRatePercent,
  ]);

  const effectiveOrderPrice = useProfitOrder ? targetSellPrice : manualOrderPrice;

  // 예상 금액 = 예상 수량 × 주문가 — 지정가 입력 시 지정가, 시장가/현재가 모드는 현재가 기준.
  // (예상 손익과 같은 가격 기준을 써서 두 표시가 어긋나지 않게 한다)
  const buyEstimatedAmount = useMemo(() => {
    const px = effectiveBuyPrice;
    if (useAmountOrder || px === undefined || px <= 0) return undefined;
    const qty = buyQuantityForPercent ?? effectiveQuantity;
    return qty !== undefined ? qty * px : undefined;
  }, [useAmountOrder, effectiveBuyPrice, buyQuantityForPercent, effectiveQuantity]);

  const sellEstimatedAmount = useMemo(() => {
    // 수익률 모드=목표 지정가, 가격 모드=지정가 입력값(없으면 현재가) — 체결 시 수령액 기준.
    const px = effectiveOrderPrice;
    if (useAmountOrder || px === undefined || px <= 0) return undefined;
    const qty = sellQuantityForPercent ?? effectiveQuantity;
    return qty !== undefined ? qty * px : undefined;
  }, [useAmountOrder, effectiveOrderPrice, sellQuantityForPercent, effectiveQuantity]);

  // 매도 예상 실수익(비용 반영) — 매도가(지정가 입력값/현재가) × 예상 수량 기준, 평단 대비.
  const sellProfitEstimate = useMemo(() => {
    if (useAmountOrder) return undefined;
    const qty = sellQuantityForPercent ?? effectiveQuantity;
    if (qty === undefined || qty <= 0) return undefined;
    if (holdingAveragePrice === undefined || holdingAveragePrice <= 0) return undefined;
    const sellPrice = effectiveOrderPrice;
    if (sellPrice === undefined || !Number.isFinite(sellPrice) || sellPrice <= 0) return undefined;
    return estimateNetSellProfit(
      holdingAveragePrice,
      qty,
      sellPrice,
      getTakeProfitCostContext(holding),
      currentPrice, // 비용 스냅샷의 기준가 — 매도가 비율로 수수료·제세금을 보정 차감
      commissionRatePercent
    );
  }, [
    useAmountOrder,
    sellQuantityForPercent,
    effectiveQuantity,
    holdingAveragePrice,
    effectiveOrderPrice,
    currentPrice,
    holding,
    commissionRatePercent,
  ]);

  useEffect(() => {
    if (priceMode === 'current' && currentPrice !== undefined) {
      setPrice(String(currentPrice));
    }
  }, [currentPrice, priceMode]);

  // 지정가 기본값은 현재가(가격변동)를 따른다. 사용자가 직접 수정하면 추종 중단.
  useEffect(() => {
    if (priceMode !== 'limit' || currentPrice === undefined || limitPriceManualRef.current) {
      return;
    }

    setPrice(String(currentPrice));
  }, [priceMode, currentPrice]);

  const handlePriceModeChange = (mode: PriceMode) => {
    setPriceMode(mode);
    setStoredPriceMode(mode);

    if (mode === 'current' && currentPrice !== undefined) {
      limitPriceManualRef.current = false;
      setPrice(String(currentPrice));
      return;
    }

    if (mode === 'market') {
      limitPriceManualRef.current = false;
      setPrice('');
      return;
    }

    if (mode === 'limit') {
      limitPriceManualRef.current = false;
      if (currentPrice !== undefined) {
        setPrice(String(currentPrice));
      }
    }
  };

  // 가격 ± 틱 스테퍼: 현재 입력값(없으면 현재가) 기준 한 틱씩 조정. 지정가 모드로 전환.
  const stepPrice = (dir: 1 | -1) => {
    const base = Number(price) || currentPrice;
    if (base === undefined || !Number.isFinite(base) || base <= 0) return;
    // 국내는 스텝 방향에 따라 경계 가격대의 호가단위가 달라지므로 이동 후 가격대 기준으로 내림 보정한다.
    const raw = base + dir * tickSizeForCurrency(base, currency);
    const next = isKrw ? floorToTickForCurrency(raw, currency) ?? raw : raw;
    if (next <= 0) return;
    if (priceMode !== 'limit') {
      setPriceMode('limit');
      setStoredPriceMode('limit');
    }
    limitPriceManualRef.current = true;
    setPrice(priceInputValue(next, currency));
  };

  // 호가 패널의 가격 탭 → 지정가 모드로 전환 + 해당 가격 입력(빠른 지정가 주문).
  useEffect(() => {
    return subscribeLimitPriceSelect((p) => {
      setPriceMode('limit');
      setStoredPriceMode('limit');
      limitPriceManualRef.current = true;
      setPrice(priceInputValue(p, currencyRef.current));
    });
  }, []);

  const handlePriceModeChangeRef = useRef(handlePriceModeChange);
  handlePriceModeChangeRef.current = handlePriceModeChange;

  // 수량 인풋 제거: %만 선택한다. 실제 주문 수량은 실행(직접 매수/매도) 시 사이드별로 환산.
  const applyQuantityPercent = (percent: number) => {
    const next = selectedQuantityPercent === percent ? undefined : percent;
    setStoredQuantityPercent(next);
    setSelectedQuantityPercent(next);
    // 비율 우선 — 직접 입력한 수량은 초기화한다.
    if (next !== undefined) setQuantity('');
  };

  // 직접 입력 우선 — 값을 입력하면 비율 선택을 해제한다.
  const handleQuantityInput = (value: string) => {
    const sanitized = sanitizeDecimalInput(value, isKrw);
    setQuantity(sanitized);
    if (sanitized.trim() !== '') setSelectedQuantityPercent(undefined);
  };

  // 수량 스테퍼(±1주) — 스텝 결과도 직접 입력으로 취급(비율 해제). 0 이하는 빈 값.
  const stepQuantity = (delta: number) => {
    const parsed = Number(quantity);
    const base = Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
    const next = Math.round((base + delta) * 10000) / 10000;
    if (next <= 0) {
      setQuantity('');
      return;
    }
    setQuantity(String(next));
    setSelectedQuantityPercent(undefined);
  };

  const clearSelectedQuantityPercent = () => {
    setSelectedQuantityPercent(undefined);
  };

  // ── 목표 수익률(%) 입력 — 인풋·±스테퍼·빠른 선택 버튼 ──
  const handleProfitRateInput = (value: string) => {
    const sanitized = sanitizeDecimalInput(value);
    setProfitRate(sanitized);
    const n = Number(sanitized);
    if (Number.isFinite(n) && n > 0) setStoredProfitTargetRate(n);
  };

  const commitProfitRate = (rate: number) => {
    setProfitRate(String(rate));
    setStoredProfitTargetRate(rate);
  };

  // 스테퍼는 0.5%p 단위 — 빠른 선택(1/3/5/10/20) 사이 미세 조정용.
  const stepProfitRate = (dir: 1 | -1) => {
    const base = profitRateNumber ?? 0;
    const next = Math.round((base + dir * 0.5) * 100) / 100;
    if (next <= 0) {
      setProfitRate('');
      return;
    }
    commitProfitRate(next);
  };

  // 매수(주문가능)·매도(보유) 어느 쪽이든 여력이 있으면 % 컨트롤 노출 (사이드 비의존)
  const showQuantityPercentButtons =
    (maxBuyQuantity !== undefined && maxBuyQuantity > 0) ||
    (effectiveSellableQuantity !== undefined && effectiveSellableQuantity > 0);

  // 금액 주문으로 전환 시 % 선택 해제 (수량 주문에서만 % 의미 있음)
  useEffect(() => {
    if (useAmountOrder) clearSelectedQuantityPercent();
  }, [useAmountOrder]);

  useEffect(() => {
    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented) return;
      if (event.metaKey || event.ctrlKey || event.altKey) return;

      if (isEditableInputFocused()) return;

      const state = shortcutStateRef.current;
      if (state.submitting) return;

      const quantityPercent = getQuantityPercentFromKey(event);
      if (quantityPercent !== undefined) {
        if (state.orderEntryMode === 'amount') return;
        event.preventDefault();
        setSelectedQuantityPercent(quantityPercent);
        setQuantity(''); // 비율 우선 — 직접 입력 수량 초기화
        return;
      }

      switch (event.code) {
        // A = 직접 매수, S = 직접 매도 (직매수/매도 실행 버튼과 동일하게 동작)
        case 'KeyA':
          // 수익률 모드는 매도 전용 — 매수 단축키 무시
          if (state.orderEntryMode === 'profit') return;
          event.preventDefault();
          executeManualRef.current('BUY');
          return;
        case 'KeyS':
          event.preventDefault();
          executeManualRef.current('SELL');
          return;
        case 'KeyW': {
          // 100% 선택
          if (state.orderEntryMode === 'amount') return;
          event.preventDefault();
          setSelectedQuantityPercent(100);
          return;
        }
        case 'BracketLeft': {
          if (state.orderEntryMode !== 'price') return;

          const nextMode = getAdjacentPriceMode(state.priceMode, -1, state.currentPrice);
          if (nextMode === state.priceMode) return;

          event.preventDefault();
          handlePriceModeChangeRef.current(nextMode);
          return;
        }
        case 'BracketRight': {
          if (state.orderEntryMode !== 'price') return;

          const nextMode = getAdjacentPriceMode(state.priceMode, 1, state.currentPrice);
          if (nextMode === state.priceMode) return;

          event.preventDefault();
          handlePriceModeChangeRef.current(nextMode);
          return;
        }
        case 'Tab': {
          const form = formRef.current;
          if (!form) return;
          event.preventDefault();
          focusNextOrderFormField(form, event.shiftKey);
          return;
        }
        default:
          return;
      }
    };

    window.addEventListener('keydown', handleKeyDown, true);
    return () => window.removeEventListener('keydown', handleKeyDown, true);
  }, []);

  const handleSubmit = async (event: React.FormEvent) => {
    event.preventDefault();

    // 실행 버튼으로만 매수/매도 결정 (상단 탭 제거)
    const effectiveSide = pendingSideRef.current ?? side;
    pendingSideRef.current = null;
    // 사이드별 %기준 수량(있으면) 우선, 없으면 직접 입력한 effectiveQuantity 사용.
    const pendingQuantity = pendingQuantityRef.current;
    pendingQuantityRef.current = null;
    // 금액 모드 '전액 매도' 여부(1회 소비).
    const sellAll = sellAllRef.current;
    sellAllRef.current = false;

    const payload: CreateOrderPayload = {
      symbol: symbol.toUpperCase(),
      side: effectiveSide,
      orderType: 'LIMIT',
      clientOrderId: crypto.randomUUID(),
    };

    if (useProfitOrder) {
      // 수익률 매도 — 평단 × (1 + 목표%) 지정가 매도 전용.
      if (effectiveSide !== 'SELL') {
        showToast('수익률 주문은 매도 전용입니다.', 'error');
        return;
      }
      if (targetSellPrice === undefined) {
        showToast('보유 평단이 없거나 목표 수익률이 올바르지 않습니다.', 'error');
        return;
      }
      const submitQuantity = pendingQuantity ?? effectiveQuantity;
      if (submitQuantity === undefined || submitQuantity <= 0) {
        showToast('수량을 입력하거나 비율(%)을 선택해 주세요.', 'error');
        return;
      }
      payload.side = 'SELL';
      payload.quantity = submitQuantity;
      payload.orderType = 'LIMIT';
      payload.price = targetSellPrice;
    } else if (useAmountOrder) {
      // 금액(시장가) 주문. 모두 시장가로 체결.
      //  - 전액 매도: 입력 금액과 무관하게 보유 전량 시장가 매도(소수점 잔량 포함).
      //  - 금액 매수/매도: 입력한 달러 금액만큼 시장가(분할) 주문.
      if (sellAll) {
        const sellQty = effectiveSellableQuantity;
        if (sellQty === undefined || sellQty <= 0) {
          showToast('매도할 보유 수량이 없습니다.', 'error');
          return;
        }
        payload.side = 'SELL';
        payload.quantity = sellQty; // 시장가라 소수점 전량 매도도 허용
        payload.orderType = 'MARKET';
      } else {
        const amount = Number(orderAmount);
        if (!Number.isFinite(amount) || amount <= 0) {
          showToast('주문 금액을 입력해 주세요.', 'error');
          return;
        }
        payload.orderAmount = amount;
        payload.orderType = 'MARKET';
      }
    } else {
      const submitQuantity = pendingQuantity ?? effectiveQuantity;
      if (submitQuantity === undefined || submitQuantity <= 0) {
        showToast('수량을 입력하거나 비율(%)을 선택해 주세요.', 'error');
        return;
      }

      payload.quantity = submitQuantity;

      if (priceMode === 'market') {
        payload.orderType = 'MARKET';
      } else if (priceMode === 'current') {
        payload.orderType = 'LIMIT';
        payload.price = floorToTickForCurrency(currentPrice, currency);
      } else {
        payload.orderType = 'LIMIT';
        payload.price = floorToTickForCurrency(Number(price || currentPrice), currency);
      }
    }

    // 국내 1억원 이상 주문은 API 가 확인 플래그를 요구한다(금액 = 지정가/현재가 × 수량).
    if (isKrw && payload.quantity !== undefined) {
      const unit = payload.price ?? currentPrice;
      if (unit !== undefined && unit * payload.quantity >= KR_HIGH_VALUE_ORDER_KRW) {
        payload.confirmHighValueOrder = true;
      }
    }

    setSubmitting(true);

    try {
      await onSubmit(payload);

      showToast(formatOrderSuccessMessage(payload, currency), 'success');
    } catch (error) {
      showToast(error instanceof Error ? error.message : '주문에 실패했습니다.', 'error');
    } finally {
      setSubmitting(false);
    }
  };

  // 가격/수익률/주문금액 라벨과 같은 줄(우측)에 두는 주문 방식 선택 (전 모드 공통)
  const entryModeSelector = (
    <SegmentedControl
      className="order-entry-modes"
      aria-label="주문 방식"
      value={orderEntryMode}
      onChange={(mode) => {
        setOrderEntryMode(mode);
        setStoredOrderEntryMode(mode);
      }}
      options={[
        { value: 'price', label: '가격' },
        {
          value: 'profit',
          label: '수익률',
          // 평단이 없으면(미보유) 수익률 매도 불가
          disabled: !(holdingAveragePrice !== undefined && holdingAveragePrice > 0),
        },
        { value: 'amount', label: '금액', disabled: isKrw },
      ]}
    />
  );

  // 비율 선택 시 인풋에 실제 예정 수량을 보여준다. 매수는 주문가능 금액, 매도는 보유 수량 기준이라 값이 달라
  // 값(value)으로 채우지 않고(채우면 직접 입력이 되어 비율이 해제됨) 안내 문구로 둘 다 표시한다.
  const quantityPlaceholder = (() => {
    if (selectedQuantityPercent === undefined) return '수량 직접 입력';
    const fmt = (n: number | undefined) => (n === undefined ? '-' : `${n.toLocaleString('ko-KR')}주`);
    const parts = useProfitOrder
      ? [`매도 ${fmt(sellQuantityForPercent)}`]
      : [`매수 ${fmt(buyQuantityForPercent)}`, `매도 ${fmt(sellQuantityForPercent)}`];
    return `${selectedQuantityPercent}% · ${parts.join(' / ')}`;
  })();

  // 수량 섹션 — 가격/수익률 모드 공통(직접 입력 + 비율 %).
  const quantitySection = (
    <div className="order-form__section">
      <Typography as="div" size={12} className="order-form__section-title">수량</Typography>
      {/* 직접 입력 시 비율 해제(입력 우선), 비율 선택 시 입력 초기화(비율 우선) */}
      <div className="order-price-row">
        <TextField
          className="order-price-field"
          type="number"
          value={quantity}
          placeholder={quantityPlaceholder}
          onChange={(e) => handleQuantityInput(e.target.value)}
        />
        <Button
          className="order-price-step"
          aria-label="1주 빼기"
          onClick={() => stepQuantity(-1)}
        >
          −
        </Button>
        <Button
          className="order-price-step"
          aria-label="1주 더하기"
          onClick={() => stepQuantity(1)}
        >
          ＋
        </Button>
      </div>
      {showQuantityPercentButtons && (
        <SegmentedControl
          className="order-quantity-percents"
          aria-label="수량 비율"
          value={selectedQuantityPercent !== undefined ? String(selectedQuantityPercent) : ''}
          onChange={(value) => applyQuantityPercent(Number(value))}
          options={QUANTITY_PERCENTAGES.map((percent) => ({
            value: String(percent),
            label: `${percent}%`,
          }))}
        />
      )}
    </div>
  );

  return (
    <form
      ref={formRef}
      className="panel order-form"
      onSubmit={handleSubmit}
      onKeyDown={(event) => {
        // Enter 로는 주문을 실행하지 않는다(버튼 또는 A/S 단축키로만).
        // 입력창에서의 암묵적 폼 제출(금액 주문 단일 입력 등)도 차단.
        if (event.key === 'Enter' && event.target instanceof HTMLInputElement) {
          event.preventDefault();
        }
      }}
    >
      <div className="order-form__body">
        {/* 시세(좌) + 보유 요약(우) 한 줄 배치 — 세로 스크롤 최소화 */}
        <div className="order-form__topline">
          <div className="order-form__quote">
            <Typography as="strong" size={18} className="order-form__quote-price">
              {currentPrice !== undefined ? formatPrice(currentPrice, currency) : '—'}
            </Typography>
            <Typography
              size={12}
              className={`order-form__quote-change${
                getKrProfitLossClass(dayChangeDiff) ? ` ${getKrProfitLossClass(dayChangeDiff)}` : ''
              }`}
            >
              {dayChange.value}
            </Typography>
          </div>

          <StockHoldingSummary
            variant="order"
            quantity={holdingQuantity}
            averagePrice={holdingAveragePrice}
            marketValue={holdingMarketValue}
            profitLoss={holdingProfitLoss}
            profitLossRate={holdingProfitLossRate}
            currency={currency}
          />
        </div>

        {/* USD·KRW 외 통화는 조회 전용 — 주문 입력/실행 UI를 숨기고 안내만 노출 */}
        {!isOrderable && (
          <Typography as="p" size={14} className="order-form__readonly-notice hint">
            이 종목은 조회 전용입니다. 시세·차트·보유 현황만 표시됩니다.
          </Typography>
        )}

        {/* 매수/매도 구분은 상단 탭이 아닌 하단 실행 버튼으로만 결정 (UX 개선) */}
        {isOrderable &&
          (useAmountOrder ? (
          <div className="order-form__section">
            <div className="order-form__field-header">
              <Typography size={14} className="order-form__field-label">주문 금액 (USD)</Typography>
              {entryModeSelector}
            </div>
            {/* required 미지정 — '전액 매도'는 금액 입력 없이도 실행되어야 하므로
                네이티브 폼 검증(requestSubmit)이 빈 금액으로 막지 않게 한다. 매수 금액은
                handleSubmit 에서 별도 검증. */}
            <TextField
              type="number"
              unit="$"
              value={orderAmount}
              onChange={(e) => setOrderAmount(sanitizeDecimalInput(e.target.value))}
            />
            {/* 빠른 금액 추가 — 누를 때마다 입력 금액에 누적(세그먼티드 아님, 독립 버튼) */}
            <div className="order-amount-quick">
              {[10, 50, 100, 500].map((usd) => (
                <Button
                  key={usd}
                  size="sm"
                  className="order-amount-quick__btn"
                  onClick={() =>
                    setOrderAmount((prev) => {
                      const cur = Number.parseFloat(prev);
                      const next = (Number.isFinite(cur) ? cur : 0) + usd;
                      // 부동소수 오차 방지 — 센트(2자리)로 반올림
                      return String(Math.round(next * 100) / 100);
                    })
                  }
                >
                  +${usd}
                </Button>
              ))}
              <Button
                size="sm"
                variant="ghost"
                className="order-amount-quick__btn order-amount-quick__reset"
                disabled={!orderAmount}
                onClick={() => setOrderAmount('')}
              >
                초기화
              </Button>
            </div>
            <Typography as="p" size={12} className="hint order-form__footer-hint">
              금액 주문은 시장가로 체결됩니다. <strong>금액 매도</strong>는 입력 금액만큼(분할),
              <strong> 전액 매도</strong>는 보유 전량을 매도합니다.
            </Typography>
          </div>
        ) : useProfitOrder ? (
          <>
            <div className="order-form__section">
              <div className="order-form__field-header">
                <Typography size={14} className="order-form__field-label">목표 수익률 (%)</Typography>
                {entryModeSelector}
              </div>
              {/* 인풋 + ±0.5%p 스테퍼 — 가격 행과 동일 배치 */}
              <div className="order-price-row">
                <TextField
                  className="order-price-field"
                  type="number"
                  value={profitRate}
                  placeholder="평단 대비 %"
                  onChange={(e) => handleProfitRateInput(e.target.value)}
                />
                <Button
                  className="order-price-step"
                  aria-label="0.5%p 내리기"
                  onClick={() => stepProfitRate(-1)}
                >
                  −
                </Button>
                <Button
                  className="order-price-step"
                  aria-label="0.5%p 올리기"
                  onClick={() => stepProfitRate(1)}
                >
                  ＋
                </Button>
              </div>
              <SegmentedControl
                className="order-profit-rates"
                aria-label="목표 수익률 선택"
                value={
                  profitRateNumber !== undefined &&
                  (PROFIT_RATE_OPTIONS as readonly number[]).includes(profitRateNumber)
                    ? String(profitRateNumber)
                    : ''
                }
                onChange={(value) => commitProfitRate(Number(value))}
                options={PROFIT_RATE_OPTIONS.map((rate) => ({
                  value: String(rate),
                  label: `${rate}%`,
                }))}
              />
              <Typography as="p" size={12} className="hint order-form__footer-hint">
                {holdingAveragePrice !== undefined && holdingAveragePrice > 0
                  ? targetSellPrice !== undefined
                    ? <>평단 {formatPrice(holdingAveragePrice, currency)} + 실수익 {profitRateNumber}% (수수료·세금 반영) → 지정가 <strong>{formatPrice(targetSellPrice, currency)}</strong> 매도</>
                    : '목표 수익률을 입력해 주세요.'
                  : '보유 종목이 아니어서 평단 기준 수익률 매도를 사용할 수 없어요.'}
              </Typography>
            </div>
            {quantitySection}
          </>
        ) : (
          <>
            <div className="order-form__section">
              <div className="order-form__field-header">
                <Typography size={14} className="order-form__field-label">가격</Typography>
                {entryModeSelector}
              </div>
              {/* 배치: [가격 인풋] [−] [+] — 스테퍼는 우측에 모아 정렬 */}
              <div className="order-price-row">
                <TextField
                  className="order-price-field"
                  type="number"
                  value={price}
                  placeholder={
                    priceMode === 'market' ? '시장가' : currentPrice ? String(currentPrice) : isKrw ? '0' : '0.00'
                  }
                  onChange={(e) => {
                    limitPriceManualRef.current = true;
                    setPrice(sanitizeDecimalInput(e.target.value, isKrw));
                  }}
                  disabled={isPriceInputDisabled}
                  required={priceMode === 'limit'}
                />
                <Button
                  className="order-price-step"
                  aria-label="한 틱 내리기"
                  onClick={() => stepPrice(-1)}
                  disabled={priceMode === 'market'}
                >
                  −
                </Button>
                <Button
                  className="order-price-step"
                  aria-label="한 틱 올리기"
                  onClick={() => stepPrice(1)}
                  disabled={priceMode === 'market'}
                >
                  ＋
                </Button>
              </div>

              <SegmentedControl
                className="order-price-modes"
                aria-label="가격 모드"
                value={priceMode}
                onChange={handlePriceModeChange}
                options={[
                  { value: 'limit', label: '지정가' },
                  { value: 'current', label: '현재가', disabled: currentPrice === undefined },
                  { value: 'market', label: '시장가' },
                ]}
              />
            </div>

            {quantitySection}
          </>
          ))}
      </div>

      <div className="order-form__submit-block">
        {/* 모바일 접힘 상태에서도 보유 요약(수량/평단/총가치)을 항상 노출. 데스크톱·모바일 펼침에서는
            order-form__body 의 요약이 보이므로 CSS 로 중복 표시를 막는다. */}
        <div className="order-form__sticky-holding">
          <StockHoldingSummary
            variant="order"
            quantity={holdingQuantity}
            averagePrice={holdingAveragePrice}
            marketValue={holdingMarketValue}
            profitLoss={holdingProfitLoss}
            profitLossRate={holdingProfitLossRate}
            currency={currency}
          />
        </div>

        {isOrderable && (
          <>
        {/* 매수 가능·손익분기·매도 가능·예상 금액은 side(매수/매도)와 무관하게 항상 노출 */}
        <div className="order-form__hints">
          <div className="order-form__buy-hints-row">
            <Typography as="p" size={12} className="hint order-form__footer-hint">
              매수 가능: {buyCapacityReady
                ? formatOrderQuantity(maxBuyQuantity ?? 0) + '주'
                : (buyingPower !== undefined || currentPrice !== undefined ? '—' : '불러오는 중...')}
            </Typography>
            {buyBreakEvenHint && (
              <>
                <Typography size={12} className="order-form__hint-divider">·</Typography>
                <Typography as="p" size={12} className="hint order-form__footer-hint">{buyBreakEvenHint}</Typography>
              </>
            )}
          </div>

          <div className="order-form__sell-hints-row">
            <Typography as="p" size={12} className="hint order-form__footer-hint">
              매도 가능: {sellCapacityReady && effectiveSellableQuantity !== undefined && effectiveSellableQuantity > 0
                ? `${effectiveSellableQuantity}주`
                : (sellCapacityReady ? '0주' : (effectiveSellableQuantity !== undefined ? '—' : '불러오는 중...'))}
            </Typography>
            {openOrderCount > 0 && onCancelAllOrders && (
              <button
                type="button"
                className="order-cancel-all"
                disabled={cancelingAll}
                onClick={handleCancelAllOrders}
              >
                {cancelingAll ? '취소 중…' : `미체결 ${openOrderCount}건 취소`}
              </button>
            )}
          </div>

          {orderEntryMode === 'price' && (
            <>
              <Typography as="p" size={14} className="order-estimated-amount">
                예상 매수{' '}
                <Typography as="strong" size={14}>
                  {buyDisplayQuantity !== undefined
                    ? `${formatOrderQuantity(buyDisplayQuantity)}주${buyEstimatedAmount !== undefined ? ` · ${formatMoney(buyEstimatedAmount, currency)}` : ''}`
                    : '—'}
                </Typography>
                {projectedBuyAverage !== undefined && (
                  <Typography
                    size={14}
                    className="order-projected-avg"
                    title="매수 체결 시 예상 평단 — 지정가(또는 현재가) 기준 추정치"
                  >
                    → 평단 {formatPrice(projectedBuyAverage, currency)}
                  </Typography>
                )}
              </Typography>
              <Typography as="p" size={14} className="order-estimated-amount sell">
                예상 매도{' '}
                <Typography as="strong" size={14}>
                  {sellDisplayQuantity !== undefined
                    ? `${formatOrderQuantity(sellDisplayQuantity)}주${sellEstimatedAmount !== undefined ? ` · ${formatMoney(sellEstimatedAmount, currency)}` : ''}`
                    : '—'}
                </Typography>
                {sellProfitEstimate && (
                  <Typography
                    size={14}
                    className={`order-sell-profit ${getKrProfitLossClass(sellProfitEstimate.profit) ?? ''}`}
                    title="매도가(지정가/현재가) 기준, 수수료·세금 반영 예상 실수익"
                  >
                    {sellProfitEstimate.profit >= 0 ? '+' : '−'}
                    {formatMoney(Math.abs(sellProfitEstimate.profit), currency)} (
                    {sellProfitEstimate.ratePercent >= 0 ? '+' : '−'}
                    {Math.abs(sellProfitEstimate.ratePercent).toFixed(2)}%)
                  </Typography>
                )}
              </Typography>
            </>
          )}

          {useProfitOrder && (
            <Typography as="p" size={14} className="order-estimated-amount sell">
              예상 매도{' '}
              <Typography as="strong" size={14}>
                {sellDisplayQuantity !== undefined
                  ? `${formatOrderQuantity(sellDisplayQuantity)}주${sellEstimatedAmount !== undefined ? ` · ${formatMoney(sellEstimatedAmount, currency)}` : ''}`
                  : '—'}
              </Typography>
              {sellProfitEstimate && (
                <Typography
                  size={14}
                  className={`order-sell-profit ${getKrProfitLossClass(sellProfitEstimate.profit) ?? ''}`}
                  title="목표 지정가 기준, 수수료·세금 반영 예상 실수익"
                >
                  {sellProfitEstimate.profit >= 0 ? '+' : '−'}
                  {formatMoney(Math.abs(sellProfitEstimate.profit), currency)} (
                  {sellProfitEstimate.ratePercent >= 0 ? '+' : '−'}
                  {Math.abs(sellProfitEstimate.ratePercent).toFixed(2)}%)
                </Typography>
              )}
            </Typography>
          )}
        </div>

        {/* 직접 입력(수량·가격)으로 실행하는 버튼. 사용자가 정한 값 그대로 주문.
            수익률 모드는 매도 전용 — 목표 지정가 매도 버튼 하나만 노출. */}
        {useProfitOrder ? (
          <div className="order-manual-actions">
            <Button
              variant="sell"
              className="order-manual-btn order-manual-btn--full"
              onClick={() => executeManual('SELL')}
              disabled={submitting || targetSellPrice === undefined}
            >
              수익률 매도
              {targetSellPrice !== undefined ? ` (${formatPrice(targetSellPrice, currency)})` : ''}
              {!quantity && selectedQuantityPercent !== undefined && (
                <span className="order-manual-btn__pct">{selectedQuantityPercent}%</span>
              )}
            </Button>
          </div>
        ) : (
          <div className="order-manual-actions">
            <Button
              variant="buy"
              className="order-manual-btn"
              onClick={() => executeManual('BUY')}
              disabled={submitting}
            >
              {useAmountOrder ? '금액 매수' : '직접 매수'}
              {!useAmountOrder && !quantity && selectedQuantityPercent !== undefined && (
                <span className="order-manual-btn__pct">{selectedQuantityPercent}%</span>
              )}
            </Button>
            <Button
              variant="sell"
              className="order-manual-btn"
              onClick={() => executeManual('SELL')}
              disabled={submitting}
            >
              {useAmountOrder ? '금액 매도' : '직접 매도'}
              {!useAmountOrder && !quantity && selectedQuantityPercent !== undefined && (
                <span className="order-manual-btn__pct">{selectedQuantityPercent}%</span>
              )}
            </Button>
          </div>
        )}

        {/* 금액(시장가) 모드 전용 — 입력 금액과 무관하게 보유 전량을 시장가로 매도.
            분할(금액) 매도는 위의 '금액 매도' 버튼으로 유지된다. */}
        {useAmountOrder && (
          <Button
            variant="sell"
            className="order-manual-btn order-manual-btn--full"
            onClick={executeSellAll}
            disabled={
              submitting || !(effectiveSellableQuantity !== undefined && effectiveSellableQuantity > 0)
            }
          >
            전액 매도{effectiveSellableQuantity !== undefined && effectiveSellableQuantity > 0
              ? ` (${formatOrderQuantity(effectiveSellableQuantity)}주)`
              : ''}
          </Button>
        )}

          </>
        )}
      </div>
    </form>
  );
}
