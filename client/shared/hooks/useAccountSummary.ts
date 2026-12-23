import { useMemo } from 'react';
import { useAppContext } from '../../app/providers/AppContext';

/**
 * 헤더의 계좌 요약(총 계좌) 표시에 쓰는 파생값.
 * 데스크톱 인라인 표시(HeaderAccountBalance)와 모바일 '내 계좌' 드롭다운
 * (HeaderAccountMenu)이 동일 계산을 공유하도록 한 곳으로 모았다.
 */
export function useAccountSummary() {
  const { isReady, buyingPower, totalMarketValue, krwBuyingPower, totalKrwMarketValue } =
    useAppContext();

  const totalAccountValue = useMemo(() => {
    if (buyingPower === undefined && totalMarketValue === undefined) return undefined;
    return (buyingPower ?? 0) + (totalMarketValue ?? 0);
  }, [buyingPower, totalMarketValue]);

  // 원화 자산(국내 보유 + 원화 예수금)은 USD 와 섞지 않고 따로 낸다. 원화 자산이 없으면 표시하지 않는다.
  const totalKrwAccountValue = useMemo(() => {
    const total = (krwBuyingPower ?? 0) + (totalKrwMarketValue ?? 0);
    return total > 0 ? total : undefined;
  }, [krwBuyingPower, totalKrwMarketValue]);

  return { isReady, totalAccountValue, totalKrwAccountValue };
}
