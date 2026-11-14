import { useEffect, useState } from 'react'
import { api } from '../api/client.ts'
import type { GitSummary } from '../api/types.ts'
import { useT } from '../i18n/index.ts'
import { EmptyState } from './EmptyState.tsx'

interface Props {
  projectId: string
  /** 테스트에서 바꿔 끼운다 */
  load?: (projectId: string) => Promise<GitSummary>
}

interface Loaded {
  /** 어느 요청의 결과인지 (프로젝트 + 새로고침 횟수) */
  key: string
  summary: GitSummary | null
  error: string | null
}

/** `2026-11-14T09:00:00+09:00` → `2026-11-14 09:00` (작성자 시각 그대로) */
const shortDate = (iso: string) => iso.slice(0, 16).replace('T', ' ')

/** 프로젝트 git 요약 (DESIGN.md 6.1 git API, 8장 오른쪽 패널) */
export function GitPanel({ projectId, load = api.git }: Props) {
  const t = useT()
  // [새로고침]을 누를 때마다 늘린다
  const [tick, setTick] = useState(0)
  const [result, setResult] = useState<Loaded | null>(null)
  const key = `${projectId}\n${tick}`

  // 프로젝트가 바뀌거나 새로고침하면 다시 읽는다. 늦게 온 이전 응답은 버린다.
  useEffect(() => {
    let cancelled = false
    load(projectId).then(
      (summary) => {
        if (!cancelled) setResult({ key, summary, error: null })
      },
      (e: unknown) => {
        if (!cancelled) setResult({ key, summary: null, error: e instanceof Error ? e.message : String(e) })
      },
    )
    return () => {
      cancelled = true
    }
  }, [key, projectId, load])

  const loading = result?.key !== key
  const summary = result?.summary ?? null
  const error = result?.error ?? null
  const refresh = () => setTick((n) => n + 1)

  return (
    <div className="git-panel">
      <div className="panel-toolbar">
        <button type="button" className="secondary" disabled={loading} onClick={refresh}>
          {loading ? t('git.loading') : t('git.refresh')}
        </button>
      </div>
      {error && (
        <p className="error" role="alert">
          {t('git.failed', { message: error })}
        </p>
      )}
      {summary && (
        <>
          <dl className="git-facts">
            <dt>{t('git.branch')}</dt>
            <dd>
              <code data-testid="git-branch">{summary.branch ?? t('git.detached')}</code>
            </dd>
            <dt>{t('git.changed')}</dt>
            <dd data-testid="git-changed">{summary.changed_files}</dd>
          </dl>

          <h3 id="git-worktrees" className="panel-heading">
            {t('git.worktrees')}
          </h3>
          <ul className="git-list" aria-labelledby="git-worktrees">
            {summary.worktrees.map((w) => (
              <li key={w.path}>
                <code className="git-path" title={w.path}>
                  {w.path}
                </code>
                <span className="muted">
                  {w.bare ? t('git.bare') : w.detached || !w.branch ? t('git.detached') : w.branch}
                </span>
              </li>
            ))}
          </ul>

          <h3 id="git-commits" className="panel-heading">
            {t('git.commits')}
          </h3>
          {summary.recent_commits.length === 0 ? (
            <EmptyState icon="git-branch" title={t('git.noCommits')} compact />
          ) : (
            <ul className="git-list" aria-labelledby="git-commits">
              {summary.recent_commits.map((c) => (
                <li key={c.hash} title={c.hash}>
                  <span className="git-commit-line">
                    <code>{c.short_hash}</code> {c.subject}
                  </span>
                  <span className="muted git-commit-meta">
                    {c.author} · {shortDate(c.date)}
                  </span>
                </li>
              ))}
            </ul>
          )}
        </>
      )}
    </div>
  )
}
