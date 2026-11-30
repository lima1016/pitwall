import type { Decision, Session } from '../api/types.ts'
import { useT } from '../i18n/index.ts'
import { answerableRequestId } from '../session.ts'
import { PermissionActions } from './PermissionActions.tsx'

interface Props {
  session: Session
  /** 없으면 버튼 없이 요약만 보인다 */
  onAnswer?: (s: Session, decision: Decision, message?: string) => void
  answering?: boolean
}

/** 권한 요청 요약과 [허용] [거부]. 크게 보기와 분할 보기 칸이 같이 쓴다 (DESIGN.md 8장). */
export function PermissionBlock({ session: s, onAnswer, answering }: Props) {
  const t = useT()
  if (s.pending?.kind !== 'permission') return null
  const requestId = answerableRequestId(s)
  return (
    <div className="card-pending">
      <div className="card-label">{t('card.permission')}</div>
      <code className="card-code">{s.pending.summary || s.pending.tool_name}</code>
      {requestId && onAnswer && (
        <PermissionActions key={requestId} busy={answering ?? false} onAnswer={(d, m) => onAnswer(s, d, m)} />
      )}
    </div>
  )
}
