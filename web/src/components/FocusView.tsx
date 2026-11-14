import type { ConnectionState } from '../api/socket.ts'
import type { Decision, Session } from '../api/types.ts'
import { useT } from '../i18n/index.ts'
import { answerableRequestId, canStop, isFinished, sessionKey, sessionName } from '../session.ts'
import { Icon } from './Icon.tsx'
import { PermissionActions } from './PermissionActions.tsx'
import { StatusBadge } from './StatusBadge.tsx'
import { Terminal } from './Terminal.tsx'

interface Props {
  session: Session
  /** 위쪽 버튼 줄에 보일 세션들 (지금 세션 포함) */
  sessions: Session[]
  projectName: string | null
  connection: ConnectionState
  stopping: boolean
  onBack: () => void
  /** 다른 세션 열기. 값은 sessionKey */
  onSelect: (key: string) => void
  onStop: (s: Session) => void
  /** 권한 요청 [허용] [거부] */
  onAnswer?: (s: Session, decision: Decision, message?: string) => void
  /** 응답을 보내는 중 */
  answering?: boolean
}

/** 크게 보기 (DESIGN.md 8장). owned 세션은 터미널, observed 세션은 IDE 안내. */
export function FocusView({
  session: s,
  sessions,
  projectName,
  connection,
  stopping,
  onBack,
  onSelect,
  onStop,
  onAnswer,
  answering,
}: Props) {
  const t = useT()
  const key = sessionKey(s)
  const finished = isFinished(s)
  const requestId = answerableRequestId(s)

  const permissionBlock = s.pending?.kind === 'permission' && (
    <div className="card-pending">
      <div className="card-label">{t('card.permission')}</div>
      <code className="card-code">{s.pending.summary || s.pending.tool_name}</code>
      {requestId && onAnswer && (
        <PermissionActions key={requestId} busy={answering ?? false} onAnswer={(d, m) => onAnswer(s, d, m)} />
      )}
    </div>
  )

  return (
    <section className="focus">
      <nav className="focus-switch" aria-label={t('focus.switch')}>
        <button type="button" className="focus-back" onClick={onBack}>
          <Icon name="arrow-left" size={14} />
          {t('focus.back')}
        </button>
        <ul>
          {sessions.map((x) => {
            const k = sessionKey(x)
            const current = k === key
            return (
              <li key={k}>
                <button
                  type="button"
                  className={`focus-tab${current ? ' active' : ''}`}
                  aria-current={current ? 'page' : undefined}
                  onClick={() => onSelect(k)}
                >
                  <StatusBadge status={x.status} />
                  <span>{sessionName(x)}</span>
                </button>
              </li>
            )
          })}
        </ul>
      </nav>

      <header className="focus-head">
        <div>
          <h2 title={s.workspace}>{sessionName(s)}</h2>
          <p className="card-meta">
            <span>{projectName ?? t('projects.unclassified')}</span>
            <span aria-hidden="true"> · </span>
            <span className={s.branch ? 'mono' : undefined}>{s.branch ?? t('card.noBranch')}</span>
            <span aria-hidden="true"> · </span>
            <span>{s.origin.kind === 'owned' ? t('origin.owned') : t('origin.observed')}</span>
          </p>
        </div>
        <div className="focus-actions">
          <StatusBadge status={s.status} />
          {canStop(s) && (
            <button type="button" className="danger" disabled={stopping} onClick={() => onStop(s)}>
              {stopping ? t('session.stopping') : t('session.stop')}
            </button>
          )}
        </div>
      </header>

      {s.origin.kind === 'owned' ? (
        <>
          {/* owned 세션은 바로 아래 터미널에서도 답할 수 있다. 보드에서 답할 수 있을 때만 버튼을 띄운다 */}
          {requestId && permissionBlock}
          {connection !== 'open' && !finished && (
            <p className="notice-bar" role="status">
              {t('focus.disconnected')}
            </p>
          )}
          {finished && <p className="muted">{t('focus.finished')}</p>}
          {/* key=tag: 첫 hook에서 id가 바뀌어도 같은 xterm을 쓴다 */}
          <Terminal
            key={s.origin.tag}
            tag={s.origin.tag}
            readOnly={finished}
            label={t('focus.terminal', { name: sessionName(s) })}
          />
        </>
      ) : (
        <div className="focus-observed">
          {permissionBlock}
          {s.pending?.kind === 'input' && (
            <div className="card-pending">
              <p className="card-message">{s.pending.message}</p>
            </div>
          )}
          {s.current_activity && (
            <p className="card-line">
              <span className="card-label">{t('card.activity')}</span> <code>{s.current_activity}</code>
            </p>
          )}
          {s.last_prompt && (
            <p className="card-line">
              <span className="card-label">{t('card.lastPrompt')}</span> {s.last_prompt}
            </p>
          )}
          <p className="card-hint">{t('card.answerInIde')}</p>
          <p className="muted">{t('focus.observed')}</p>
        </div>
      )}
    </section>
  )
}
