import { useEffect, useMemo, useRef, useState, type FormEvent, type KeyboardEvent } from 'react'
import { api } from '../api/client.ts'
import type { DiscoverCandidate } from '../api/types.ts'
import { useT } from '../i18n/index.ts'
import { EmptyState } from './EmptyState.tsx'
import { Icon } from './Icon.tsx'

interface Props {
  /** 그 경로로 프로젝트를 등록한다. 실패하면 reject (메시지를 창 안에 보여 준다) */
  onAdd: (path: string) => Promise<void>
  onClose: () => void
}

type Discovery =
  | { state: 'loading' }
  | { state: 'ok'; found: DiscoverCandidate[] }
  | { state: 'error'; message: string }

const messageOf = (e: unknown) => (e instanceof Error ? e.message : String(e))

/**
 * 프로젝트 추가 창 (DESIGN.md 8장). `GET /api/discover` 후보를 검색해서 고르면 바로 등록한다.
 * 자동 탐색에 없는 폴더를 위해 경로 직접 입력은 접어서 남겨 둔다.
 */
export function AddProjectDialog({ onAdd, onClose }: Props) {
  const t = useT()
  const [discovery, setDiscovery] = useState<Discovery>({ state: 'loading' })
  const [query, setQuery] = useState('')
  const [manual, setManual] = useState('')
  const [error, setError] = useState<string | null>(null)
  // 등록 요청 중이면 다른 선택을 막는다. ref는 같은 렌더 안의 연속 클릭도 막는다.
  const [adding, setAdding] = useState(false)
  const addingRef = useRef(false)

  useEffect(() => {
    let cancelled = false
    api.discover().then(
      (found) => !cancelled && setDiscovery({ state: 'ok', found }),
      (e: unknown) => !cancelled && setDiscovery({ state: 'error', message: messageOf(e) }),
    )
    return () => {
      cancelled = true
    }
  }, [])

  const shown = useMemo(() => {
    if (discovery.state !== 'ok') return []
    const q = query.trim().toLowerCase()
    if (!q) return discovery.found
    return discovery.found.filter((c) => c.name.toLowerCase().includes(q) || c.path.toLowerCase().includes(q))
  }, [discovery, query])

  const add = async (path: string) => {
    if (addingRef.current) return
    addingRef.current = true
    setAdding(true)
    setError(null)
    try {
      await onAdd(path)
      onClose()
    } catch (e) {
      setError(t('add.failed', { message: messageOf(e) }))
    } finally {
      addingRef.current = false
      setAdding(false)
    }
  }

  const submitManual = (e: FormEvent) => {
    e.preventDefault()
    if (manual.trim()) void add(manual.trim())
  }

  const onKeyDown = (e: KeyboardEvent) => {
    if (e.key === 'Escape') onClose()
  }

  const found = discovery.state === 'ok' ? discovery.found : []

  return (
    <div className="dialog-backdrop">
      <div
        className="dialog add-dialog"
        role="dialog"
        aria-modal="true"
        aria-labelledby="add-project-title"
        onKeyDown={onKeyDown}
      >
        <div className="dialog-head">
          <h2 id="add-project-title">{t('add.title')}</h2>
          <button type="button" className="icon-button" aria-label={t('add.close')} title={t('add.close')} onClick={onClose}>
            <Icon name="x" size={16} />
          </button>
        </div>

        <input
          type="search"
          className="add-search"
          aria-label={t('add.search')}
          placeholder={t('add.searchPlaceholder')}
          value={query}
          autoFocus
          onChange={(e) => setQuery(e.target.value)}
        />

        {discovery.state === 'loading' && (
          <p className="muted" role="status">
            {t('add.searching')}
          </p>
        )}
        {discovery.state === 'error' && (
          <p className="error" role="alert">
            {t('add.discoverFailed', { message: discovery.message })}
          </p>
        )}
        {discovery.state === 'ok' && found.length === 0 && (
          <EmptyState icon="folder" title={t('add.empty.title')} description={t('add.empty')} compact />
        )}
        {discovery.state === 'ok' && found.length > 0 && shown.length === 0 && (
          <EmptyState icon="folder" title={t('add.noMatch.title')} description={t('add.noMatch')} compact />
        )}
        {shown.length > 0 && (
          <ul className="candidates">
            {shown.map((c) => (
              <li key={c.path}>
                <button type="button" className="candidate" disabled={adding} onClick={() => void add(c.path)}>
                  <Icon name="folder" size={14} className="candidate-icon" />
                  <span className="candidate-name">{c.name}</span>{' '}
                  <span className="candidate-path">{c.path}</span>
                </button>
              </li>
            ))}
          </ul>
        )}

        {error && (
          <p className="error" role="alert">
            {error}
          </p>
        )}

        <details className="manual-add">
          <summary>{t('add.manual')}</summary>
          <form className="add-row" onSubmit={submitManual}>
            <input
              aria-label={t('add.manualLabel')}
              value={manual}
              placeholder={t('projects.addPlaceholder')}
              onChange={(e) => setManual(e.target.value)}
            />
            <button type="submit" disabled={adding}>
              {t('projects.addSubmit')}
            </button>
          </form>
        </details>
      </div>
    </div>
  )
}
