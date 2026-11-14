import { useId, useState, type FormEvent } from 'react'
import type { Decision } from '../api/types.ts'
import { useT } from '../i18n/index.ts'

interface Props {
  /** 응답을 보내는 중. 모든 버튼을 막는다 (중복 클릭 방지) */
  busy: boolean
  /** 거부 사유는 비어 있으면 undefined (서버가 기본 사유를 넣는다) */
  onAnswer: (decision: Decision, message?: string) => void
}

/** 권한 요청의 [허용] [거부] (DESIGN.md 4.4, 8장). [거부]는 사유 입력칸(선택)을 먼저 연다. */
export function PermissionActions({ busy, onAnswer }: Props) {
  const t = useT()
  const reasonId = useId()
  const [denying, setDenying] = useState(false)
  const [reason, setReason] = useState('')

  const sendDeny = (e: FormEvent) => {
    e.preventDefault()
    if (busy) return
    const message = reason.trim()
    onAnswer('deny', message || undefined)
  }

  const sending = busy && (
    <span className="permission-sending" role="status">
      {t('permission.sending')}
    </span>
  )

  if (denying) {
    return (
      <form className="permission-deny" onSubmit={sendDeny}>
        <label htmlFor={reasonId}>{t('permission.denyReason')}</label>
        <input
          id={reasonId}
          value={reason}
          placeholder={t('permission.denyPlaceholder')}
          autoFocus
          disabled={busy}
          onChange={(e) => setReason(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === 'Escape') setDenying(false)
          }}
        />
        <div className="permission-actions">
          <button type="submit" className="danger" disabled={busy}>
            {t('permission.denySubmit')}
          </button>
          <button type="button" className="secondary" disabled={busy} onClick={() => setDenying(false)}>
            {t('permission.cancel')}
          </button>
          {sending}
        </div>
      </form>
    )
  }

  return (
    <div className="permission-actions" role="group" aria-label={t('permission.actions')}>
      <button type="button" className="primary" disabled={busy} onClick={() => onAnswer('allow', undefined)}>
        {t('permission.allow')}
      </button>
      <button type="button" className="danger" disabled={busy} onClick={() => setDenying(true)}>
        {t('permission.deny')}
      </button>
      {sending}
    </div>
  )
}
