import { useEffect, useState } from 'react';
import { useAiAnalysis } from '../shared/hooks/useAiAnalysis';
import { safeHttpUrl, type AiNewsItem } from '../shared/lib/aiAnalysis';
import { Button } from '../shared/ui/Button';
import { Typography } from '../shared/ui/Typography';

interface AiAnalysisPanelProps {
  symbol: string;
  stockName?: string;
  /** 지표 스냅샷 — 준비되지 않았으면(undefined) 실행 버튼이 비활성화된다. */
  snapshot: unknown;
}

const IMPACT_LABEL: Record<AiNewsItem['impact'], string> = {
  positive: '긍정',
  negative: '부정',
  neutral: '중립',
};

const formatTime = (ms: number) =>
  new Date(ms).toLocaleString('ko-KR', {
    month: 'numeric',
    day: 'numeric',
    hour: '2-digit',
    minute: '2-digit',
  });

function BulletList({ title, items }: { title: string; items: string[] }) {
  if (items.length === 0) return null;
  return (
    <div className="ai-analysis__block">
      <Typography size={12} className="ai-analysis__block-title">{title}</Typography>
      <ul>
        {items.map((item, index) => (
          <li key={index}>{item}</li>
        ))}
      </ul>
    </div>
  );
}

/**
 * AI 분석 — 사용자가 버튼을 눌렀을 때만 실행한다(자동 호출 없음).
 * 서버가 로컬 `claude -p` 로 웹 검색(뉴스·증시)과 지표 해석을 수행한다. 결과는 참고용 의견이며 매매 지시가 아니다.
 */
export function AiAnalysisPanel({ symbol, stockName, snapshot }: AiAnalysisPanelProps) {
  const { state, running, requestError, start } = useAiAnalysis(symbol);
  const [now, setNow] = useState(() => Date.now());

  useEffect(() => {
    if (!running) return;
    const timer = setInterval(() => setNow(Date.now()), 1000);
    return () => clearInterval(timer);
  }, [running]);

  const analysis = state?.analysis ?? null;
  const elapsedSec = state ? Math.max(0, Math.round((now - state.startedAt) / 1000)) : 0;
  const error = requestError ?? (state?.status === 'error' ? state.error : null);

  return (
    <div className="ai-analysis">
      <div className="evidence-panel__header evidence-panel__header--sub">
        <Typography size={12} className="evidence-panel__title">AI 분석</Typography>
        <Typography size={12} className="evidence-panel__note">
          뉴스·증시 맥락과 지표 해석 · 개인 의견이며 틀릴 수 있고 매매 지시가 아닙니다
        </Typography>
        <Button
          className="ai-analysis__run"
          disabled={running || snapshot === undefined}
          onClick={() => void start(stockName, snapshot)}
        >
          {running ? `분석 중… ${elapsedSec}초` : analysis ? '다시 분석' : 'AI 분석 실행'}
        </Button>
      </div>

      {running && (
        <Typography size={12} className="hint">
          웹 검색으로 최근 뉴스와 증시 상황을 확인하는 중입니다. 보통 1~3분 걸리며, 화면을 이동해도 서버에서 계속 진행됩니다.
        </Typography>
      )}
      {error && (
        <Typography size={12} className="ai-analysis__error">
          {error}
          {analysis ? ' (아래는 이전 분석 결과입니다)' : ''}
        </Typography>
      )}
      {!analysis && !running && !error && (
        <Typography size={12} className="hint">
          버튼을 누르면 이 종목의 최근 뉴스·증시 상황을 검색하고, 위 지표와 함께 종합 의견을 정리합니다. (구독 사용량이 소모됩니다)
        </Typography>
      )}

      {analysis && (
        <div className="ai-analysis__result">
          <Typography size={12} className="ai-analysis__time">
            {state?.finishedAt ? `${formatTime(state.finishedAt)} 분석` : ''}
            {state?.model ? ` · ${state.model}` : ''}
          </Typography>
          <p className="ai-analysis__headline">{analysis.headline}</p>

          <div className="ai-analysis__block">
            <Typography size={12} className="ai-analysis__block-title">증시 환경</Typography>
            <p>{analysis.marketContext}</p>
          </div>

          {analysis.news.length > 0 && (
            <div className="ai-analysis__block">
              <Typography size={12} className="ai-analysis__block-title">관련 소식</Typography>
              <ul className="ai-analysis__news">
                {analysis.news.map((item, index) => {
                  const href = safeHttpUrl(item.url);
                  return (
                    <li key={index}>
                      <span className={`ai-analysis__impact ai-analysis__impact--${item.impact}`}>
                        {IMPACT_LABEL[item.impact]}
                      </span>
                      <strong>
                        {href ? (
                          <a href={href} target="_blank" rel="noopener noreferrer">
                            {item.title}
                          </a>
                        ) : (
                          item.title
                        )}
                      </strong>
                      {item.date && <span className="ai-analysis__date"> · {item.date}</span>}
                      <div>{item.summary}</div>
                    </li>
                  );
                })}
              </ul>
            </div>
          )}

          <div className="ai-analysis__block">
            <Typography size={12} className="ai-analysis__block-title">종합 해석 (AI 의견)</Typography>
            <p>{analysis.interpretation}</p>
          </div>
          <BulletList title="긍정 요인" items={analysis.positives} />
          <BulletList title="부정 요인" items={analysis.negatives} />
          <BulletList title="리스크" items={analysis.risks} />
          <BulletList title="앞으로 확인할 점" items={analysis.checkpoints} />
        </div>
      )}
    </div>
  );
}
