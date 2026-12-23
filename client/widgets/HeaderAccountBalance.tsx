import { formatKrw, formatUsd } from '../shared/lib/formatHoldings';
import { useAccountSummary } from '../shared/hooks/useAccountSummary';
import { Typography } from '../shared/ui/Typography';

export function HeaderAccountBalance() {
  const { isReady, totalAccountValue, totalKrwAccountValue } = useAccountSummary();

  if (!isReady) return null;

  return (
    <div className="header-finance" aria-label="총 계좌">
      <div className="header-account-balance">
        <Typography size={12} className="header-account-balance__label">총 계좌</Typography>
        <div className="header-account-balance__amounts">
          <Typography as="strong" size={16} className="header-account-balance__value">
            {formatUsd(totalAccountValue)}
          </Typography>
          {totalKrwAccountValue !== undefined && (
            <Typography as="strong" size={16} className="header-account-balance__value">
              {formatKrw(totalKrwAccountValue)}
            </Typography>
          )}
        </div>
      </div>
    </div>
  );
}
