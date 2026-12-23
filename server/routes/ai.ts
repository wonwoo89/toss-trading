import { Router } from 'express';
import { MAX_SNAPSHOT_BYTES, getAiJob, startAiAnalysis, type AiJob } from '../lib/ai-analysis.js';

export const aiRouter = Router();

const SYMBOL_PATTERN = /^[A-Z0-9][A-Z0-9.-]{0,11}$/;

function toBody(job: AiJob | undefined) {
  if (!job) return { result: null };
  return {
    result: {
      status: job.status,
      startedAt: job.startedAt,
      finishedAt: job.finishedAt ?? null,
      model: job.model,
      analysis: job.result ?? null,
      error: job.error ?? null,
    },
  };
}

// 마지막 분석 상태/결과 조회 — 진행 중이면 status=running.
aiRouter.get('/analysis/:symbol', (req, res) => {
  res.json(toBody(getAiJob(req.params.symbol.toUpperCase())));
});

// 분석 시작 — 오래 걸리므로(웹 검색 포함) 즉시 202 로 응답하고 GET 으로 진행을 확인한다.
aiRouter.post('/analysis/:symbol', (req, res) => {
  const symbol = req.params.symbol.toUpperCase();
  if (!SYMBOL_PATTERN.test(symbol)) {
    res.status(400).json({ error: { message: 'invalid symbol' } });
    return;
  }
  const { name, snapshot } = (req.body ?? {}) as { name?: unknown; snapshot?: unknown };
  if (snapshot === undefined || typeof snapshot !== 'object' || snapshot === null) {
    res.status(400).json({ error: { message: 'snapshot required' } });
    return;
  }
  if (JSON.stringify(snapshot).length > MAX_SNAPSHOT_BYTES) {
    res.status(413).json({ error: { message: 'snapshot too large' } });
    return;
  }
  const safeName = typeof name === 'string' ? name.trim().slice(0, 60) : undefined;
  const { job, busy } = startAiAnalysis(symbol, safeName || undefined, snapshot);
  if (busy) {
    res.status(429).json({ error: { message: '다른 AI 분석이 진행 중입니다. 잠시 후 다시 시도해 주세요.' } });
    return;
  }
  res.status(202).json(toBody(job));
});
