import { Fragment, useEffect, useMemo, useRef, useState, useSyncExternalStore } from 'react';
import { useNavigate } from 'react-router-dom';
import { OpenOrdersPanel } from './OpenOrdersPanel';
import { PortfolioStats } from './PortfolioStats';
import { RecentViewedList } from './RecentViewedList';
import { SegmentedControl } from '../shared/ui/SegmentedControl';
import { Typography } from '../shared/ui/Typography';
import { formatMoney, formatProfitLoss, getKrProfitLossClass } from '../shared/lib/formatHoldings';
import { HOLDINGS_SORT_OPTIONS, sortHoldings, type HoldingsSort } from '../entities/position';
import {
  getHoldingsSort,
  setHoldingsSort,
  subscribeHoldingsSort,
} from '../shared/lib/holdingsSortPreference';
import type { HoldingItem, Order } from '../shared/types';

const LIST_TAB_OPTIONS = [
  { value: 'holdings', label: '보유' },
  { value: 'recent', label: '최근' },
] as const;

interface PortfolioSidebarProps {
  /** 보유 종목 클릭으로 종목 이동 시 호출 — 모바일에서 차트 탭 전환에 사용. */
  onNavigateToStock?: (symbol: string) => void;
  buyingPower?: number;
  totalMarketValue?: number;
  totalProfitLoss?: number;
  totalProfitLossRate?: number;
  /** 국내(KRW) 보유 합계 — USD 합계와 섞지 않고 따로 표시. */
  krwTotals?: { marketValue: number; profitLoss: number; profitLossRate?: number };
  holdings: HoldingItem[];
  hiddenHoldings?: HoldingItem[];
  onToggleHidden?: (symbol: string) => void;
  openOrders: Order[];
  activeSymbol?: string;
  holdingsPollIntervalMs?: number;
  holdingsRefreshing?: boolean;
  onCancelOrder: (orderId: string) => Promise<void>;
}

interface HoldingRowProps {
  item: HoldingItem;
  /** Option+숫자 단축키 번호 뱃지(상위 9개, 보이는 목록만). */
  hotkey?: number;
  isActive: boolean;
  /** 평가금액 변동 flash(보이는 목록만). */
  flash?: 'up' | 'down';
  /** 숨긴 종목 목록의 행 — 버튼이 '표시'(다시 보이기)로 바뀐다. */
  hidden?: boolean;
  onSelect: (symbol: string) => void;
  onToggleHidden?: (symbol: string) => void;
}

/**
 * 보유 종목 한 줄. 숨기기 버튼은 수량 옆(둘째 줄 빈 공간)에 둔다 — 평가금액·종목명과 겹치지 않고,
 * 보이지 않을 때도 레이아웃을 흔들지 않는다(hover/focus 시 표시, 터치는 상시 표시).
 * 행 전체가 클릭 영역이라 <button> 안에 <button> 을 둘 수 없어 role="button" 인 div 를 쓴다.
 */
function HoldingRow({
  item,
  hotkey,
  isActive,
  flash,
  hidden = false,
  onSelect,
  onToggleHidden,
}: HoldingRowProps) {
  return (
    <li className="portfolio-holding-row">
      <div
        role="button"
        tabIndex={0}
        className={`portfolio-holding-item${hidden ? ' is-hidden' : ''}${isActive ? ' is-active' : ''}`}
        onClick={() => onSelect(item.symbol)}
        onKeyDown={(event) => {
          if (event.target !== event.currentTarget) return;
          if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault();
            onSelect(item.symbol);
          }
        }}
      >
        <div className="portfolio-holding-item__main">
          <span className="portfolio-holding-item__label-group">
            {hotkey !== undefined && (
              <Typography
                size={10}
                className="portfolio-holding-item__hotkey"
                aria-hidden="true"
                title={`Option+${hotkey} 로 이동`}
              >
                {hotkey}
              </Typography>
            )}
            {/* 한글 종목명을 먼저(주 표기), 코드·티커는 뒤에 보조로 표시. 이름이 없으면 코드만. */}
            {item.name && (
              <Typography
                size={14}
                truncate
                title={item.name}
                className="portfolio-holding-item__name"
              >
                {item.name}
              </Typography>
            )}
            <Typography
              size={item.name ? 12 : 14}
              className={`portfolio-holding-item__symbol${item.name ? ' is-secondary' : ''}`}
            >
              {item.symbol}
            </Typography>
          </span>
          <Typography
            size={14}
            className={`portfolio-holding-item__value ${flash ? `price-flash-${flash}` : ''}`}
          >
            {formatMoney(item.marketValue, item.currency)}
          </Typography>
        </div>
        <div className="portfolio-holding-item__meta">
          <span className="portfolio-holding-item__qty-group">
            <Typography size={12} className="portfolio-holding-item__qty">
              {item.quantity.toLocaleString('en-US', { maximumFractionDigits: 4 })}주
            </Typography>
            {onToggleHidden && (
              <button
                type="button"
                className="portfolio-holding-hide"
                title={hidden ? '자산에 다시 표시' : '자산에서 숨기기'}
                aria-label={`${item.symbol} ${hidden ? '자산에 다시 표시' : '자산에서 숨기기'}`}
                onClick={(event) => {
                  event.stopPropagation();
                  onToggleHidden(item.symbol);
                }}
              >
                {hidden ? '표시' : '숨기기'}
              </button>
            )}
          </span>
          <Typography
            size={12}
            className={`portfolio-holding-item__pl ${getKrProfitLossClass(item.profitLoss) ?? ''}`}
          >
            {formatProfitLoss(item.profitLoss, item.profitLossRate, item.currency)}
          </Typography>
        </div>
      </div>
    </li>
  );
}

export function PortfolioSidebar({
  onNavigateToStock,
  buyingPower,
  totalMarketValue,
  totalProfitLoss,
  totalProfitLossRate,
  krwTotals,
  holdings,
  hiddenHoldings = [],
  onToggleHidden,
  openOrders,
  activeSymbol,
  holdingsPollIntervalMs = 5000,
  holdingsRefreshing,
  onCancelOrder,
}: PortfolioSidebarProps) {
  const navigate = useNavigate();
  const [showHidden, setShowHidden] = useState(false);
  // 보유 종목 패널 탭 — 보유 / 최근 조회.
  const [listTab, setListTab] = useState<'holdings' | 'recent'>('holdings');
  // 보유 목록 정렬 방식(브라우저에 저장). 번호 뱃지와 Option+숫자 단축키도 이 표시 순서를 따른다.
  const sort = useSyncExternalStore(subscribeHoldingsSort, getHoldingsSort);
  // 해외(USD)·국내(KRW)로 그룹을 나누고, 정렬은 그룹 안에서 적용한다. 번호 뱃지·단축키도 이 표시 순서를 따른다.
  const holdingGroups = useMemo(() => {
    const overseas = holdings.filter((item) => item.currency !== 'KRW');
    const domestic = holdings.filter((item) => item.currency === 'KRW');
    return [
      { key: 'overseas', label: '해외', currency: 'USD', items: sortHoldings(overseas, sort) },
      { key: 'domestic', label: '국내', currency: 'KRW', items: sortHoldings(domestic, sort) },
    ].filter((group) => group.items.length > 0);
  }, [holdings, sort]);
  const sortedHoldings = useMemo(
    () => holdingGroups.flatMap((group) => group.items),
    [holdingGroups]
  );

  // 보유 종목 가치/PL 실시간 flash (UI/UX)
  const prevValuesRef = useRef<Record<string, number>>({});
  const [flashes, setFlashes] = useState<Record<string, 'up' | 'down'>>({});

  useEffect(() => {
    const nextFlashes: Record<string, 'up' | 'down'> = {};
    holdings.forEach((item) => {
      const prev = prevValuesRef.current[item.symbol];
      const curr = item.marketValue ?? 0;
      if (prev != null && curr !== prev) {
        nextFlashes[item.symbol] = curr > prev ? 'up' : 'down';
      }
      prevValuesRef.current[item.symbol] = curr;
    });

    if (Object.keys(nextFlashes).length > 0) {
      setFlashes(nextFlashes);
      const t = setTimeout(() => setFlashes({}), 700);
      return () => clearTimeout(t);
    }
  }, [holdings]);

  const onNavigateToStockRef = useRef(onNavigateToStock);
  onNavigateToStockRef.current = onNavigateToStock;

  const goToStock = (symbol: string) => {
    onNavigateToStock?.(symbol);
    navigate(`/stock/${symbol}`);
  };

  // Option(Alt) + 1~9 로 보이는 보유종목(표시 순서)으로 빠르게 이동.
  // 입력창 포커스 중에는 무시(다른 단축키와 동일 정책). holdings 는 폴링으로 자주 바뀌므로
  // ref 로 최신값만 참조해 리스너를 재바인딩하지 않는다.
  const holdingsRef = useRef(sortedHoldings);
  holdingsRef.current = sortedHoldings;

  useEffect(() => {
    const handleKeyDown = (event: KeyboardEvent) => {
      if (!event.altKey || event.metaKey || event.ctrlKey) return;

      const match = event.code.match(/^Digit([1-9])$/);
      if (!match) return;

      const active = document.activeElement;
      const isInputFocused =
        active instanceof HTMLElement &&
        (active.isContentEditable ||
          active.tagName === 'INPUT' ||
          active.tagName === 'TEXTAREA' ||
          active.tagName === 'SELECT');
      if (isInputFocused) return;

      const target = holdingsRef.current[Number(match[1]) - 1];
      if (!target) return;

      event.preventDefault();
      onNavigateToStockRef.current?.(target.symbol);
      navigate(`/stock/${target.symbol}`);
    };

    window.addEventListener('keydown', handleKeyDown);
    return () => window.removeEventListener('keydown', handleKeyDown);
  }, [navigate]);

  const refreshNotice = (
    <Typography size={12} className="price-meta portfolio-holdings-refresh">
      <span
        className={`refresh-dot${holdingsRefreshing ? ' is-active' : ''}`}
        aria-hidden={!holdingsRefreshing}
      />
      {holdingsPollIntervalMs / 1000}초마다 갱신
    </Typography>
  );

  return (
    <aside className="portfolio-sidebar">
      <section className="panel portfolio-sidebar__summary">
        <PortfolioStats
          buyingPower={buyingPower}
          totalMarketValue={totalMarketValue}
          totalProfitLoss={totalProfitLoss}
          totalProfitLossRate={totalProfitLossRate}
          krwTotals={krwTotals}
        />
      </section>
      <section className="panel portfolio-sidebar__holdings">
        <div className="panel-title">
          <SegmentedControl
            aria-label="종목 목록 선택"
            options={LIST_TAB_OPTIONS}
            value={listTab}
            onChange={setListTab}
          />
        </div>

        <div className="panel-body portfolio-holdings-list">
          {listTab === 'recent' ? (
            <RecentViewedList
              holdings={holdings}
              activeSymbol={activeSymbol}
              onSelect={goToStock}
            />
          ) : (
            <>
              {holdings.length > 1 && (
                <div className="portfolio-holdings-sort">
                  <select
                    className="portfolio-holdings-sort__select"
                    aria-label="보유 종목 정렬"
                    value={sort}
                    onChange={(event) => {
                      setHoldingsSort(event.target.value as HoldingsSort);
                      // 포커스가 select 에 남으면 Option+숫자 단축키가 입력창 포커스로 간주돼 막힌다.
                      event.target.blur();
                    }}
                  >
                    {HOLDINGS_SORT_OPTIONS.map((option) => (
                      <option key={option.value} value={option.value}>
                        {option.label}
                      </option>
                    ))}
                  </select>
                </div>
              )}
              {refreshNotice}
              {holdings.length === 0 ? (
                <Typography size={14} as="p" className="hint">
                  보유한 종목이 없습니다.
                </Typography>
              ) : (
                <ul className="portfolio-holdings-list__items">
                  {holdingGroups.map((group) => {
                    const offset = holdingGroups
                      .slice(0, holdingGroups.indexOf(group))
                      .reduce((sum, g) => sum + g.items.length, 0);
                    return (
                      <Fragment key={group.key}>
                        {/* 해외·국내가 모두 있을 때만 그룹 소제목(종목 수·평가금액 합계)을 보여준다. */}
                        {holdingGroups.length > 1 && (
                          <li className="portfolio-holdings-group" role="presentation">
                            <Typography size={12} className="portfolio-holdings-group__label">
                              {group.label} · {group.items.length}
                            </Typography>
                            <Typography size={12} className="portfolio-holdings-group__total">
                              {formatMoney(
                                group.items.reduce((sum, item) => sum + (item.marketValue ?? 0), 0),
                                group.currency
                              )}
                            </Typography>
                          </li>
                        )}
                        {group.items.map((item, i) => {
                          const index = offset + i;
                          const isActive =
                            item.symbol.toUpperCase() === activeSymbol?.toUpperCase();
                          // Option+1~9 단축키와 대응하는 번호 뱃지(상위 9개, 데스크톱 전용).
                          const hotkey = index < 9 ? index + 1 : undefined;

                          return (
                            <HoldingRow
                              key={item.symbol}
                              item={item}
                              hotkey={hotkey}
                              isActive={isActive}
                              flash={flashes[item.symbol]}
                              onSelect={goToStock}
                              onToggleHidden={onToggleHidden}
                            />
                          );
                        })}
                      </Fragment>
                    );
                  })}
                </ul>
              )}

              {hiddenHoldings.length > 0 && (
                <div className="portfolio-hidden">
                  <button
                    type="button"
                    className="portfolio-hidden__toggle"
                    onClick={() => setShowHidden((prev) => !prev)}
                    aria-expanded={showHidden}
                  >
                    <Typography size={12}>숨긴 종목 {hiddenHoldings.length}개</Typography>
                    <Typography size={12} className="portfolio-hidden__chevron">
                      {showHidden ? '▾' : '▸'}
                    </Typography>
                  </button>

                  {showHidden && (
                    <ul className="portfolio-holdings-list__items portfolio-hidden__items">
                      {hiddenHoldings.map((item) => {
                        const isActive = item.symbol.toUpperCase() === activeSymbol?.toUpperCase();

                        return (
                          <HoldingRow
                            key={item.symbol}
                            item={item}
                            hidden
                            isActive={isActive}
                            onSelect={goToStock}
                            onToggleHidden={onToggleHidden}
                          />
                        );
                      })}
                    </ul>
                  )}
                </div>
              )}
            </>
          )}
        </div>
      </section>

      <OpenOrdersPanel
        openOrders={openOrders}
        onCancel={onCancelOrder}
        holdingsSnapshot={Object.fromEntries(
          [...holdings, ...hiddenHoldings]
            .filter((h) => typeof h.averagePrice === 'number' && h.averagePrice > 0)
            .map((h) => [
              h.symbol.toUpperCase(),
              { quantity: h.quantity ?? 0, averagePrice: h.averagePrice as number },
            ])
        )}
      />
    </aside>
  );
}
