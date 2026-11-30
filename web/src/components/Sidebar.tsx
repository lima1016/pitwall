import { useEffect, useRef, useState, type KeyboardEvent } from 'react'
import type { ProjectSummary, Session, Status } from '../api/types.ts'
import { useT } from '../i18n/index.ts'
import type { ProjectFilter } from '../store.ts'
import { sessionName } from '../session.ts'
import { AddProjectDialog } from './AddProjectDialog.tsx'
import { Icon, type IconName } from './Icon.tsx'
import { StatusBadge } from './StatusBadge.tsx'

interface Props {
  projects: ProjectSummary[]
  sessions: Session[]
  filter: ProjectFilter
  onFilter: (f: ProjectFilter) => void
  /** 경로로 프로젝트 등록. 실패하면 reject (추가 창이 오류를 창 안에 보여 준다) */
  onAdd: (path: string) => Promise<void>
  onRemove: (p: ProjectSummary) => void
  /** 그 프로젝트를 고른 상태로 새 세션 창 열기 */
  onNewSession?: (projectId: string) => void
  /** 그 프로젝트의 메모리/Git 패널 열기 (필터와 별개, DESIGN.md 8장) */
  onOpenPanel?: (projectId: string) => void
  /** 창 없이 메인 폴더에서 바로 세션 시작 (DESIGN.md 8장). 실패하면 reject */
  onQuickStart?: (projectId: string) => Promise<void>
  error: string | null
}

const isLive = (s: Session) => !['ended', 'failed', 'stopped'].includes(s.status)
const isWaiting = (s: Session) => s.status === 'needs_permission' || s.status === 'needs_input'

// 프로젝트 줄에 점을 찍는 살아 있는 상태 (표시 순서). 색은 StatusBadge의 badge-*와 같다.
const DOT_STATUSES: readonly Status[] = ['working', 'needs_permission', 'needs_input', 'idle', 'starting']

export function Sidebar({
  projects,
  sessions,
  filter,
  onFilter,
  onAdd,
  onRemove,
  onNewSession,
  onOpenPanel,
  onQuickStart,
  error,
}: Props) {
  const t = useT()
  // 프로젝트 추가 창 (DESIGN.md 8장)
  const [adding, setAdding] = useState(false)
  // 바로 시작을 보내는 중인 프로젝트 id. ref는 같은 렌더 안의 연속 클릭도 막는다.
  const [starting, setStarting] = useState<ReadonlySet<string>>(new Set())
  const startingRef = useRef(new Set<string>())
  const [startError, setStartError] = useState<string | null>(null)
  // 더보기 메뉴가 열린 프로젝트 id. 한 번에 하나만 열린다.
  const [menuFor, setMenuFor] = useState<string | null>(null)
  const navRef = useRef<HTMLUListElement>(null)
  const waiting = sessions.filter(isWaiting)

  // 메뉴 밖을 누르면 닫는다
  useEffect(() => {
    if (menuFor === null) return
    const close = (e: MouseEvent) => {
      const open = navRef.current?.querySelector('li.menu-open .nav-actions')
      if (!open?.contains(e.target as Node)) setMenuFor(null)
    }
    document.addEventListener('mousedown', close)
    return () => document.removeEventListener('mousedown', close)
  }, [menuFor])

  // Esc: 닫고 포커스를 ⋯ 버튼으로 돌려준다
  const onMenuKeyDown = (e: KeyboardEvent<HTMLDivElement>) => {
    if (e.key !== 'Escape') return
    const trigger = e.currentTarget.parentElement?.querySelector<HTMLButtonElement>('.nav-more')
    setMenuFor(null)
    trigger?.focus()
  }
  const unclassified = sessions.filter((s) => s.project_id === null && isLive(s))

  const quickStart = async (p: ProjectSummary) => {
    if (!onQuickStart || startingRef.current.has(p.id)) return
    startingRef.current.add(p.id)
    setStarting(new Set(startingRef.current))
    setStartError(null)
    try {
      await onQuickStart(p.id)
    } catch (e) {
      setStartError(t('projects.quickStartFailed', { name: p.name, message: e instanceof Error ? e.message : String(e) }))
    } finally {
      startingRef.current.delete(p.id)
      setStarting(new Set(startingRef.current))
    }
  }

  // 상태 종류별로 점 하나 + 개수. 색만으로 구분하지 않도록 이름을 title/aria-label에 쓴다.
  // 살아 있는 상태 뒤에 끝난 세션: done(ended+stopped)과 failed (DESIGN.md 8장)
  const statusCounts = (list: Session[]) => {
    const count = (statuses: readonly Status[]) => list.filter((s) => statuses.includes(s.status)).length
    return [
      ...DOT_STATUSES.map((st) => ({ key: st, label: t(`status.${st}`), n: count([st]) })),
      { key: 'done', label: t('projects.done'), n: count(['ended', 'stopped']) },
      { key: 'failed', label: t('status.failed'), n: count(['failed']) },
    ].filter((c) => c.n > 0)
  }
  // 호버 title: 상태별 개수 전체 ("Working 1 · Done 2 · Failed 1")
  const countsTitle = (list: Session[]) =>
    statusCounts(list)
      .map((c) => `${c.label} ${c.n}`)
      .join(' · ') || undefined

  // 상태 종류별로 점 하나 + 개수. 색만으로 구분하지 않도록 이름을 title/aria-label에 쓴다.
  const statusDots = (list: Session[]) => {
    const dots = statusCounts(list)
    if (dots.length === 0) return null
    return (
      <span className="nav-dots">
        {dots.map(({ key, label, n }) => (
          <span
            key={key}
            className={`nav-dot dot-${key}`}
            role="img"
            title={`${label}: ${n}`}
            aria-label={`${label}: ${n}`}
          >
            {key === 'done' ? <Icon name="check-circle" size={10} /> : <i aria-hidden="true" />}
            <span aria-hidden="true">{n}</span>
          </span>
        ))}
      </span>
    )
  }

  const item = (
    id: ProjectFilter,
    label: string,
    list: Session[],
    extra?: React.ReactNode,
    icon: IconName = 'folder',
    showDots = false,
  ) => (
    <li key={id} className={menuFor === id ? 'menu-open' : undefined}>
      <button
        type="button"
        className={`nav-item${filter === id ? ' active' : ''}`}
        aria-current={filter === id}
        title={showDots ? countsTitle(list) : undefined}
        onClick={() => onFilter(id)}
      >
        <Icon name={icon} size={14} className="nav-icon" />
        <span className="nav-name">{label}</span>
        {showDots && statusDots(list)}
        <span className="nav-count">{list.filter(isLive).length}</span>
        {list.some(isWaiting) && (
          <span className="nav-waiting">{list.filter(isWaiting).length}</span>
        )}
      </button>
      {extra}
    </li>
  )

  return (
    <aside className="sidebar">
      <section>
        <h2>{t('projects.title')}</h2>
        <button type="button" className="add-project" onClick={() => setAdding(true)}>
          <Icon name="plus" size={14} />
          {t('projects.add')}
        </button>
        {adding && <AddProjectDialog onAdd={onAdd} onClose={() => setAdding(false)} />}
        <ul className="nav" ref={navRef}>
          {item('all', t('projects.all'), sessions, undefined, 'columns')}
          {projects.map((p) =>
            item(
              p.id,
              p.name,
              sessions.filter((s) => s.project_id === p.id),
              <div className="nav-actions">
                {onQuickStart && (
                  <button
                    type="button"
                    className="nav-quick"
                    title={t('projects.quickStart', { name: p.name })}
                    aria-label={t('projects.quickStart', { name: p.name })}
                    disabled={starting.has(p.id)}
                    onClick={() => void quickStart(p)}
                  >
                    <Icon name="play" size={12} />
                  </button>
                )}
                <button
                  type="button"
                  className="nav-more"
                  title={t('projects.more', { name: p.name })}
                  aria-label={t('projects.more', { name: p.name })}
                  aria-haspopup="menu"
                  aria-expanded={menuFor === p.id}
                  onClick={() => setMenuFor(menuFor === p.id ? null : p.id)}
                >
                  <Icon name="more-horizontal" size={16} />
                </button>
                {menuFor === p.id && (
                  <div className="nav-menu" role="menu" onKeyDown={onMenuKeyDown}>
                    {onOpenPanel && (
                      <button
                        type="button"
                        role="menuitem"
                        title={t('projects.openPanel', { name: p.name })}
                        aria-label={t('projects.openPanel', { name: p.name })}
                        onClick={() => {
                          setMenuFor(null)
                          onOpenPanel(p.id)
                        }}
                      >
                        {t('projects.openPanelMenu')}
                      </button>
                    )}
                    {onNewSession && (
                      <button
                        type="button"
                        role="menuitem"
                        title={t('projects.newSession', { name: p.name })}
                        aria-label={t('projects.newSession', { name: p.name })}
                        onClick={() => {
                          setMenuFor(null)
                          onNewSession(p.id)
                        }}
                      >
                        {t('projects.newSessionMenu')}
                      </button>
                    )}
                    <button
                      type="button"
                      role="menuitem"
                      className="danger-item"
                      title={t('projects.remove')}
                      aria-label={`${t('projects.remove')}: ${p.name}`}
                      onClick={() => {
                        setMenuFor(null)
                        onRemove(p)
                      }}
                    >
                      {t('projects.remove')}
                    </button>
                  </div>
                )}
              </div>,
              'folder',
              true,
            ),
          )}
          {unclassified.length > 0 && item('unclassified', t('projects.unclassified'), unclassified, undefined, 'inbox')}
        </ul>
        {startError && (
          <p className="error" role="alert">
            {startError}
          </p>
        )}
        {error && <p className="error">{error}</p>}
      </section>

      <section>
        <h2>{t('waiting.title')}</h2>
        {waiting.length === 0 ? (
          <p className="muted">{t('waiting.empty')}</p>
        ) : (
          <ul className="waiting">
            {waiting.map((s) => (
              <li key={s.id}>
                <a href={`#session-${s.id}`}>{sessionName(s)}</a>
                <StatusBadge status={s.status} />
              </li>
            ))}
          </ul>
        )}
        <p className="shortcut-hint">{t('waiting.keys')}</p>
      </section>
    </aside>
  )
}
