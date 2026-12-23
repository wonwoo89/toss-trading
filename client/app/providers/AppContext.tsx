import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useState,
  type ReactNode,
} from 'react';
import { api } from '../../shared/api/client';
import { toNumber, unwrapResult } from '../../shared/lib/parse';
import type { Account } from '../../shared/types';

interface AppContextValue {
  accounts: Account[];
  selectedAccountSeq?: string;
  setSelectedAccountSeq: (accountSeq: string) => void;
  buyingPower?: number;
  setBuyingPower: (value?: number) => void;
  totalMarketValue?: number;
  setTotalMarketValue: (value?: number) => void;
  /** 원화(KRW) 매수가능금액 — USD 와 합산하지 않고 별도로 보관. */
  krwBuyingPower?: number;
  setKrwBuyingPower: (value?: number) => void;
  /** 국내(KRW) 보유 평가금액 합계(숨김 포함). */
  totalKrwMarketValue?: number;
  setTotalKrwMarketValue: (value?: number) => void;
  isReady: boolean;
  bootstrapError: string | null;
}

const AppContext = createContext<AppContextValue | null>(null);

let bootstrapPromise: Promise<void> | null = null;

export function AppProvider({ children }: { children: ReactNode }) {
  const [accounts, setAccounts] = useState<Account[]>([]);
  const [selectedAccountSeq, setSelectedAccountSeq] = useState<string>();
  const [buyingPower, setBuyingPower] = useState<number>();
  const [totalMarketValue, setTotalMarketValue] = useState<number>();
  const [krwBuyingPower, setKrwBuyingPower] = useState<number>();
  const [totalKrwMarketValue, setTotalKrwMarketValue] = useState<number>();
  const [isReady, setIsReady] = useState(false);
  const [bootstrapError, setBootstrapError] = useState<string | null>(null);

  useEffect(() => {
    if (!bootstrapPromise) {
      bootstrapPromise = (async () => {
        const accountsRes = await api.getAccounts();
        const accountList = unwrapResult(accountsRes).map((account) => ({
          accountSeq: account.accountSeq,
          accountNo: account.accountNo,
          accountName: account.accountType ?? account.accountNo,
        }));

        setAccounts(accountList);
        setSelectedAccountSeq(String(accountList[0]?.accountSeq ?? ''));
      })();
    }

    bootstrapPromise
      .then(() => {
        setBootstrapError(null);
        setIsReady(true);
      })
      .catch((error: unknown) => {
        bootstrapPromise = null;
        setBootstrapError(error instanceof Error ? error.message : '초기화에 실패했습니다.');
      });
  }, []);

  useEffect(() => {
    if (!isReady || !selectedAccountSeq) return;

    void api
      .getBuyingPower(selectedAccountSeq)
      .then((res) => setBuyingPower(toNumber(unwrapResult(res).cashBuyingPower)))
      .catch(() => {});
    void api
      .getBuyingPower(selectedAccountSeq, 'KRW')
      .then((res) => setKrwBuyingPower(toNumber(unwrapResult(res).cashBuyingPower)))
      .catch(() => {});
  }, [isReady, selectedAccountSeq]);

  const value = useMemo(
    () => ({
      accounts,
      selectedAccountSeq,
      setSelectedAccountSeq,
      buyingPower,
      setBuyingPower,
      totalMarketValue,
      setTotalMarketValue,
      krwBuyingPower,
      setKrwBuyingPower,
      totalKrwMarketValue,
      setTotalKrwMarketValue,
      isReady,
      bootstrapError,
    }),
    [
      accounts,
      bootstrapError,
      buyingPower,
      isReady,
      selectedAccountSeq,
      totalMarketValue,
      krwBuyingPower,
      totalKrwMarketValue,
    ]
  );

  return <AppContext.Provider value={value}>{children}</AppContext.Provider>;
}

export function useAppContext() {
  const context = useContext(AppContext);
  if (!context) {
    throw new Error('useAppContext must be used within AppProvider');
  }
  return context;
}

export function useRequireAccountSeq() {
  const { selectedAccountSeq } = useAppContext();

  return useCallback(() => {
    if (!selectedAccountSeq) {
      throw new Error('계좌를 먼저 선택해 주세요.');
    }
    return selectedAccountSeq;
  }, [selectedAccountSeq]);
}
