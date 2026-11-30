import type { ConnectionState } from '../api/socket.ts'
import type { Decision, Session } from '../api/types.ts'
import { useT } from '../i18n/index.ts'
import { canStop, isFinished, MAX_PINNED, sessionKey, sessionName } from '../session.ts'
import { Icon } from './Icon.tsx'
import { PermissionBlock } from './PermissionBlock.tsx'
import { StatusBadge } from './StatusBadge.tsx'
import { Terminal } from './Terminal.tsx'

interface Props {
  /** 고정된 세션 (고정한 순서, 살아 있는 것만) */
  panes: Session[]
  /** 아직 고정되지 않은 세션. 위쪽 줄에서 칸으로 더할 수 있다 */
  others: Session[]
  connection: ConnectionState
  /** 중지 요청 중인 sessionKey */
  stopping: ReadonlySet<string>
  isAnswering: (s: Session) => boolean
  /** 값은 sessionKey */
  onUnpin: (key: string) => void
  onPin: (key: string) => void
  onStop: (s: Session) => void
  onAnswer?: (s: Session, decision: Decision, message?: string) => void
}

/**
 * 분할 보기 (DESIGN.md 8장). 고정한 세션을 최대 4칸 grid로 나란히 보여 준다.
 * 칸마다 `Terminal`을 따로 마운트하고, `PtyHub`가 tag별로 구독을 따로 받는다.
 */
export function SplitView({ panes, others, connection, stopping, isAnswering, onUnpin, onPin, onStop, onAnswer }: Props) {
  const t = useT()
  const full = panes.length >= MAX_PINNED
  return (
    <section className="split" aria-label={t('split.region')}>
      {others.length > 0 && (
        <nav className="focus-switch" aria-label={t('split.add')}>
          <ul>
            {others.map((x) => (
              <li key={sessionKey(x)}>
                <button
                  type="button"
                  className="focus-tab"
                  aria-label={`${t('split.add')}: ${sessionName(x)}`}
                  title={full ? t('split.limit', { max: String(MAX_PINNED) }) : t('split.add')}
                  disabled={full}
                  onClick={() => onPin(sessionKey(x))}
                >
                  <Icon name="plus" size={12} />
                  <StatusBadge status={x.status} />
                  <span>{sessionName(x)}</span>
                </button>
              </li>
            ))}
          </ul>
        </nav>
      )}
      {connection !== 'open' && panes.some((s) => !isFinished(s)) && (
        <p className="notice-bar" role="status">
          {t('focus.disconnected')}
        </p>
      )}
      <div className="split-grid" data-count={panes.length}>
        {panes.map((s) => {
          const key = sessionKey(s)
          const finished = isFinished(s)
          return (
            <article key={key} className="split-pane" aria-label={t('split.pane', { name: sessionName(s) })}>
              <header className="split-pane-head">
                <h3 title={s.workspace}>{sessionName(s)}</h3>
                <StatusBadge status={s.status} />
                <div className="split-pane-actions">
                  {canStop(s) && (
                    <button type="button" className="danger" disabled={stopping.has(key)} onClick={() => onStop(s)}>
                      {stopping.has(key) ? t('session.stopping') : t('session.stop')}
                    </button>
                  )}
                  <button
                    type="button"
                    className="pin-button pinned"
                    aria-label={`${t('split.unpin')}: ${sessionName(s)}`}
                    title={t('split.unpin')}
                    onClick={() => onUnpin(key)}
                  >
                    <Icon name="x" size={14} />
                  </button>
                </div>
              </header>
              <div className="split-pane-body">
                {/* 칸 안에서도 답할 수 있게. owned는 보드에서 답할 수 있을 때만 (크게 보기와 같은 규칙) */}
                <PermissionBlock session={s} onAnswer={onAnswer} answering={isAnswering(s)} />
                {s.origin.kind === 'owned' ? (
                  // key=tag: 첫 hook에서 id가 바뀌어도 같은 xterm을 쓴다
                  <Terminal
                    key={s.origin.tag}
                    tag={s.origin.tag}
                    readOnly={finished}
                    label={t('focus.terminal', { name: sessionName(s) })}
                  />
                ) : (
                  <div className="focus-observed">
                    {s.pending?.kind === 'input' && <p className="card-message">{s.pending.message}</p>}
                    {s.current_activity && (
                      <p className="card-line">
                        <span className="card-label">{t('card.activity')}</span> <code>{s.current_activity}</code>
                      </p>
                    )}
                    <p className="card-hint">{t('card.answerInIde')}</p>
                  </div>
                )}
              </div>
            </article>
          )
        })}
      </div>
    </section>
  )
}
