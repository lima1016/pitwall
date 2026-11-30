import type { Decision, Session } from '../api/types.ts'
import { useT } from '../i18n/index.ts'
import { answerableRequestId, canStop, isFinished, isOwned, isWaiting, sessionName } from '../session.ts'
import { Icon } from './Icon.tsx'
import { PermissionActions } from './PermissionActions.tsx'
import { PinButton } from './PinButton.tsx'
import { StatusBadge } from './StatusBadge.tsx'

interface Props {
  session: Session
  projectName: string | null
  onRegister?: (path: string) => void
  /** 크게 보기 열기 */
  onOpen?: () => void
  /** owned 세션 중지 */
  onStop?: (s: Session) => void
  stopping?: boolean
  /** 권한 요청 [허용] [거부]. 없으면 버튼을 숨긴다 */
  onAnswer?: (s: Session, decision: Decision, message?: string) => void
  /** 응답을 보내는 중 */
  answering?: boolean
  /** 키보드로 고른 대기 세션 */
  selected?: boolean
  /** 끝난 세션을 보드에서 지운다. 끝난 상태일 때만 버튼이 보인다 */
  onDismiss?: (s: Session) => void
  dismissing?: boolean
  /** 있으면 [분할 보기에 추가] 토글을 보인다 */
  onTogglePin?: () => void
  pinned?: boolean
  /** 고정이 최대 개수다 */
  pinFull?: boolean
}

export function SessionCard({
  session: s,
  projectName,
  onRegister,
  onOpen,
  onStop,
  stopping,
  onAnswer,
  answering,
  selected,
  onDismiss,
  dismissing,
  onTogglePin,
  pinned,
  pinFull,
}: Props) {
  const t = useT()
  const waiting = isWaiting(s)
  const requestId = answerableRequestId(s)
  const owned = isOwned(s)
  // owned 세션은 pitwall 터미널에서, observed 세션은 IDE 터미널에서 답한다.
  const answerHint = owned ? t('card.answerInTerminal') : t('card.answerInIde')
  return (
    <article
      className={`card${waiting ? ' card-waiting' : ''}${selected ? ' card-selected' : ''}`}
      data-session={s.id}
      data-openable={onOpen ? '' : undefined}
      aria-current={selected ? 'true' : undefined}
      // 카드 빈 곳을 눌러도 크게 보기. 안쪽 버튼·링크·입력칸은 자기 동작만 한다 (제목 버튼 포함:
      // 키보드 접근은 제목 버튼이 맡으므로 카드 자체에는 role/tabIndex를 두지 않는다).
      onClick={
        onOpen
          ? (e) => {
              if (!(e.target as HTMLElement).closest('button, a, input, textarea, select')) onOpen()
            }
          : undefined
      }
    >
      <header className="card-head">
        <h3 className="card-title" title={s.workspace}>
          {onOpen ? (
            <button type="button" className="card-open" title={t('card.openHint')} onClick={onOpen}>
              {sessionName(s)}
            </button>
          ) : (
            sessionName(s)
          )}
        </h3>
        <StatusBadge status={s.status} />
        {/* 끝난 세션은 분할 보기에 둘 수 없다 (고정에서 자동으로 빠진다) */}
        {onTogglePin && !isFinished(s) && (
          <PinButton session={s} pinned={pinned ?? false} full={pinFull ?? false} onToggle={onTogglePin} />
        )}
        {/* 서버가 끝난 상태로 보낸 카드에만. 상태 판단은 서버를 따른다 (DESIGN.md 13장) */}
        {onDismiss && isFinished(s) && (
          <button
            type="button"
            className="card-dismiss"
            title={t('session.dismiss')}
            aria-label={`${t('session.dismiss')}: ${sessionName(s)}`}
            disabled={dismissing}
            onClick={() => onDismiss(s)}
          >
            <Icon name="x" size={14} />
          </button>
        )}
      </header>
      <p className="card-meta">
        <span>{projectName ?? t('projects.unclassified')}</span>
        <span aria-hidden="true"> · </span>
        <Icon name="git-branch" size={12} className="meta-icon" />
        <span className={s.branch ? 'mono' : undefined}>{s.branch ?? t('card.noBranch')}</span>
        {owned && (
          <>
            <span aria-hidden="true"> · </span>
            <span className="card-origin">{t('origin.owned')}</span>
          </>
        )}
        {s.stale && <span className="card-stale"> · {t('card.stale')}</span>}
      </p>

      {s.pending?.kind === 'permission' && (
        <div className="card-pending">
          <div className="card-label">{t('card.permission')}</div>
          <code className="card-code">{s.pending.summary || s.pending.tool_name}</code>
          {requestId && onAnswer ? (
            <PermissionActions key={requestId} busy={answering ?? false} onAnswer={(d, m) => onAnswer(s, d, m)} />
          ) : (
            <p className="card-hint">{answerHint}</p>
          )}
        </div>
      )}
      {s.pending?.kind === 'input' && (
        <div className="card-pending">
          <p className="card-message">{s.pending.message}</p>
          <p className="card-hint">{answerHint}</p>
        </div>
      )}

      {!waiting && s.current_activity && (
        <p className="card-line">
          <span className="card-label">{t('card.activity')}</span> <code>{s.current_activity}</code>
        </p>
      )}
      {s.last_prompt && (
        <p className="card-line card-prompt" title={s.last_prompt}>
          <span className="card-label">{t('card.lastPrompt')}</span> {s.last_prompt}
        </p>
      )}
      {projectName === null && onRegister && (
        <button type="button" className="link" onClick={() => onRegister(s.workspace)}>
          {t('projects.registerHint')}
        </button>
      )}
      {onStop && canStop(s) && (
        <div className="card-actions">
          <button type="button" className="danger" disabled={stopping} onClick={() => onStop(s)}>
            {stopping ? t('session.stopping') : t('session.stop')}
          </button>
        </div>
      )}
    </article>
  )
}
