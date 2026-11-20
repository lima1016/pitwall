import type { ConnectionState } from '../api/socket.ts'
import type { Session } from '../api/types.ts'
import { LANGS, useLang, useT } from '../i18n/index.ts'
import { countByGroup } from '../session.ts'
import { Icon, Wordmark, type IconName } from './Icon.tsx'

interface Props {
  sessions: Session[]
  connection: ConnectionState
  /** 없으면 [+ 새 세션] 버튼을 숨긴다 (토큰이 없을 때) */
  onNewSession?: () => void
  /** 보드/대시보드 토글. 둘 다 없으면 토글을 숨긴다 (토큰이 없을 때) */
  view?: View
  onViewChange?: (view: View) => void
  /** 크게 보기 중이던 세션이 있는 채로 대시보드에 온 경우, 그 세션으로 돌아가는 칩 */
  resumeSession?: { name: string; onResume: () => void }
}

export type View = 'board' | 'dashboard'
const VIEWS: readonly View[] = ['board', 'dashboard']
const VIEW_ICONS: Record<View, IconName> = { board: 'columns', dashboard: 'layout-dashboard' }

export function TopBar({ sessions, connection, onNewSession, view, onViewChange, resumeSession }: Props) {
  const t = useT()
  const { lang, setLang } = useLang()
  const { waiting, working, done } = countByGroup(sessions)

  return (
    <header className="topbar">
      <div className="brand">
        <Wordmark size={22} />
        <h1>pitwall</h1>
        <span className="muted">{t('app.tagline')}</span>
      </div>
      <dl className="counters">
        <div className={waiting > 0 ? 'counter hot' : 'counter'}>
          <dt>{t('top.waiting')}</dt>
          <dd data-testid="count-waiting">{waiting}</dd>
        </div>
        <div className="counter">
          <dt>{t('top.working')}</dt>
          <dd data-testid="count-working">{working}</dd>
        </div>
        <div className="counter">
          <dt>{t('top.done')}</dt>
          <dd data-testid="count-done">{done}</dd>
        </div>
      </dl>
      {view && onViewChange && (
        <div className="view-toggle" role="group" aria-label={t('top.view')}>
          {VIEWS.map((v) => (
            <button key={v} type="button" aria-pressed={view === v} onClick={() => onViewChange(v)}>
              <Icon name={VIEW_ICONS[v]} size={14} />
              {t(`top.${v}`)}
            </button>
          ))}
        </div>
      )}
      {resumeSession && (
        <button type="button" className="resume-chip" onClick={resumeSession.onResume}>
          <Icon name="arrow-left" size={12} />
          {t('top.resume', { name: resumeSession.name })}
        </button>
      )}
      {onNewSession && (
        <button type="button" className="primary with-icon" onClick={onNewSession}>
          <Icon name="plus" size={14} />
          {t('top.newSession')}
        </button>
      )}
      <div className="topbar-right">
        <span className={`conn conn-${connection}`} role="status">
          {t(`conn.${connection}`)}
        </span>
        <div className="lang" role="group" aria-label={t('top.language')}>
          {LANGS.map((l) => (
            <button
              key={l}
              type="button"
              aria-pressed={lang === l}
              className={lang === l ? 'active' : ''}
              onClick={() => setLang(l)}
            >
              {l === 'ko' ? '한국어' : 'English'}
            </button>
          ))}
        </div>
      </div>
    </header>
  )
}
