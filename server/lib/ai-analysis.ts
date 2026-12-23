import { spawn } from 'node:child_process';
import { mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';

/**
 * AI 분석 — 로컬 `claude -p` 를 호출해 종목의 뉴스·증시 맥락과 지표 해석을 받는다.
 * - 구독 로그인 또는 CLAUDE_CODE_OAUTH_TOKEN 을 그대로 사용(API 키는 의도치 않은 과금 방지를 위해 제거).
 * - 도구는 웹 검색/조회만 허용하고, 빈 임시 디렉터리에서 실행해 프로젝트 파일·설정에 접근하지 못하게 한다.
 * - 보유 종목·수량·금액 같은 계정 정보는 프롬프트에 넣지 않는다(시세·지표 스냅샷만 전달).
 */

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

export type AiJobStatus = 'running' | 'done' | 'error';

export interface AiJob {
  symbol: string;
  status: AiJobStatus;
  startedAt: number;
  finishedAt?: number;
  model: string;
  result?: AiAnalysisResult;
  error?: string;
}

const SCHEMA = {
  type: 'object',
  properties: {
    headline: { type: 'string' },
    marketContext: { type: 'string' },
    news: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          title: { type: 'string' },
          summary: { type: 'string' },
          date: { type: 'string' },
          url: { type: 'string' },
          impact: { type: 'string', enum: ['positive', 'negative', 'neutral'] },
        },
        required: ['title', 'summary', 'impact'],
      },
    },
    interpretation: { type: 'string' },
    positives: { type: 'array', items: { type: 'string' } },
    negatives: { type: 'array', items: { type: 'string' } },
    risks: { type: 'array', items: { type: 'string' } },
    checkpoints: { type: 'array', items: { type: 'string' } },
  },
  required: [
    'headline',
    'marketContext',
    'news',
    'interpretation',
    'positives',
    'negatives',
    'risks',
    'checkpoints',
  ],
} as const;

const MODEL = process.env.AI_ANALYSIS_MODEL?.trim() || 'sonnet';
const TIMEOUT_MS = 5 * 60 * 1000;
const MAX_CONCURRENT = 2;
export const MAX_SNAPSHOT_BYTES = 60_000;

const jobs = new Map<string, AiJob>();
let sandboxDir: string | undefined;

export function getAiJob(symbol: string): AiJob | undefined {
  return jobs.get(symbol);
}

function runningCount() {
  let count = 0;
  for (const job of jobs.values()) if (job.status === 'running') count += 1;
  return count;
}

function buildPrompt(symbol: string, name: string | undefined, snapshot: unknown) {
  const today = new Date().toLocaleDateString('ko-KR', {
    timeZone: 'Asia/Seoul',
    year: 'numeric',
    month: 'long',
    day: 'numeric',
    weekday: 'long',
  });
  return `오늘은 ${today}(한국 시간)입니다. 개인 투자자가 직접 판단하고 주문하기 위한 참고 자료로, 아래 종목의 최근 상황을 정리해 주세요.

종목: ${name ? `${name} (${symbol})` : symbol}

[1] 아래는 증권사 API 시세로 계산한 객관 지표 스냅샷입니다(JSON). 수치는 그대로 신뢰하고 다시 계산하지 마세요.
${JSON.stringify(snapshot)}

[2] 웹 검색으로 아래를 확인하세요. 최근 1~2주 내 소식을 우선하고, 날짜를 반드시 적으세요.
- 이 종목·회사의 최근 뉴스(실적, 공시, 계약, 수급 이슈 등)
- 소속 업종·테마 동향
- 해당 시장의 전반적 증시 분위기(국내 종목이면 코스피·코스닥·환율, 미국 종목이면 주요 지수·금리·섹터)
검색해도 확인되지 않는 내용은 "확인되지 않음"이라고 쓰고 추측으로 채우지 마세요.

[3] 작성 원칙
- 사실(뉴스·수치)과 당신의 해석을 구분하세요. interpretation 에는 "개인 의견이며 틀릴 수 있음"을 전제로 지표와 뉴스를 종합한 견해를 쓰세요.
- "사세요/파세요" 같은 직접적인 매매 지시, 목표가 제시, 수익 보장 표현은 쓰지 마세요. 대신 긍정 요인·부정 요인·리스크·앞으로 확인할 점을 나누어 쓰세요.
- 지표가 극단적이면(급등락, 거래량 급증, 신규 상장 등) 그 의미와 해석상 주의점을 짚어 주세요.
- 뉴스는 최대 6건, 각 항목 summary 는 2문장 이내, 출처 url 이 있으면 넣으세요. 나머지 배열은 항목당 한 문장, 3~5개씩.
- 모든 내용은 한국어로 작성하세요.`;
}

function childEnv(): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = { ...process.env };
  // 구독 대신 API 과금으로 빠지지 않도록 제거하고, 토스 인증 정보는 하위 프로세스에 넘기지 않는다.
  delete env.ANTHROPIC_API_KEY;
  delete env.ANTHROPIC_AUTH_TOKEN;
  for (const key of Object.keys(env)) if (key.startsWith('TOSS_')) delete env[key];
  return env;
}

function runClaude(prompt: string): Promise<AiAnalysisResult> {
  sandboxDir ??= mkdtempSync(path.join(tmpdir(), 'toss-ai-'));
  return new Promise((resolve, reject) => {
    const child = spawn(
      'claude',
      [
        '-p',
        '--model',
        MODEL,
        '--output-format',
        'json',
        '--json-schema',
        JSON.stringify(SCHEMA),
        '--tools',
        'WebSearch,WebFetch',
        '--allowedTools',
        'WebSearch',
        'WebFetch',
        '--strict-mcp-config',
        '--disable-slash-commands',
        '--setting-sources',
        '',
        '--no-session-persistence',
        '--max-turns',
        '25',
      ],
      { cwd: sandboxDir, env: childEnv(), stdio: ['pipe', 'pipe', 'pipe'] }
    );

    let stdout = '';
    let stderr = '';
    let settled = false;
    const finish = (fn: () => void) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      fn();
    };
    const timer = setTimeout(() => {
      child.kill('SIGKILL');
      finish(() => reject(new Error('AI 분석이 시간 제한(5분)을 넘어 중단되었습니다.')));
    }, TIMEOUT_MS);

    child.stdout.on('data', (chunk: Buffer) => (stdout += chunk.toString()));
    child.stderr.on('data', (chunk: Buffer) => (stderr += chunk.toString().slice(0, 2000)));
    child.on('error', (error: NodeJS.ErrnoException) =>
      finish(() =>
        reject(
          new Error(
            error.code === 'ENOENT'
              ? 'claude CLI 를 찾을 수 없습니다. 서버를 실행하는 환경에 Claude Code 가 설치·로그인되어 있어야 합니다.'
              : `claude 실행 실패: ${error.message}`
          )
        )
      )
    );
    child.on('close', (code) =>
      finish(() => {
        try {
          const parsed = JSON.parse(stdout) as {
            is_error?: boolean;
            result?: string;
            structured_output?: AiAnalysisResult;
          };
          if (parsed.is_error) {
            reject(new Error(String(parsed.result ?? 'AI 분석에 실패했습니다.').slice(0, 300)));
            return;
          }
          if (!parsed.structured_output || typeof parsed.structured_output.headline !== 'string') {
            reject(new Error('AI 응답 형식이 올바르지 않습니다. 다시 시도해 주세요.'));
            return;
          }
          resolve(parsed.structured_output);
        } catch {
          reject(
            new Error(
              code === 0
                ? 'AI 응답을 해석하지 못했습니다.'
                : `claude 가 비정상 종료했습니다(code ${code}). ${stderr.trim().slice(0, 200)}`
            )
          );
        }
      })
    );

    child.stdin.on('error', () => undefined);
    child.stdin.end(prompt);
  });
}

/** 분석을 시작한다. 같은 종목이 이미 실행 중이면 그 작업을 그대로 돌려준다. */
export function startAiAnalysis(
  symbol: string,
  name: string | undefined,
  snapshot: unknown
): { job: AiJob; busy?: boolean } {
  const existing = jobs.get(symbol);
  if (existing?.status === 'running') return { job: existing };
  if (runningCount() >= MAX_CONCURRENT) {
    return { job: existing ?? { symbol, status: 'error', startedAt: Date.now(), model: MODEL }, busy: true };
  }

  const job: AiJob = { symbol, status: 'running', startedAt: Date.now(), model: MODEL };
  // 이전 결과가 있어도 새 실행이 실패하면 오류만 남기지 않도록, 성공 전까지 이전 결과를 보존한다.
  const previous = existing?.status === 'done' ? existing : undefined;
  jobs.set(symbol, job);
  runClaude(buildPrompt(symbol, name, snapshot))
    .then((result) => {
      job.status = 'done';
      job.result = result;
      job.finishedAt = Date.now();
    })
    .catch((error: unknown) => {
      job.status = 'error';
      job.error = error instanceof Error ? error.message : String(error);
      job.finishedAt = Date.now();
      if (previous) {
        job.result = previous.result;
      }
    });
  return { job };
}
