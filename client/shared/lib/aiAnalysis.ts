/** AI 분석 API 응답 타입 — 서버 `server/lib/ai-analysis.ts` 와 동일한 형태. */

export interface AiNewsItem {
  title: string;
  summary: string;
  date?: string;
  url?: string;
  impact: 'positive' | 'negative' | 'neutral';
}

export interface AiAnalysisResult {
  headline: string;
  marketContext: string;
  news: AiNewsItem[];
  interpretation: string;
  positives: string[];
  negatives: string[];
  risks: string[];
  checkpoints: string[];
}

export interface AiAnalysisState {
  status: 'running' | 'done' | 'error';
  startedAt: number;
  finishedAt: number | null;
  model: string;
  analysis: AiAnalysisResult | null;
  error: string | null;
}

/** 서버가 허용하는 링크만(https) 렌더링한다. */
export function safeHttpUrl(url: string | undefined): string | undefined {
  if (!url) return undefined;
  try {
    const parsed = new URL(url);
    return parsed.protocol === 'https:' || parsed.protocol === 'http:' ? parsed.href : undefined;
  } catch {
    return undefined;
  }
}
