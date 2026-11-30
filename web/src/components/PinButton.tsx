import type { Session } from '../api/types.ts'
import { useT } from '../i18n/index.ts'
import { MAX_PINNED, sessionName } from '../session.ts'
import { Icon } from './Icon.tsx'

interface Props {
  session: Session
  pinned: boolean
  /** 고정된 세션이 이미 최대 개수다 */
  full: boolean
  onToggle: () => void
}

/** [분할 보기에 추가] 토글. 이름은 그대로 두고 `aria-pressed`로 상태를 알린다 (DESIGN.md 8장). */
export function PinButton({ session: s, pinned, full, onToggle }: Props) {
  const t = useT()
  const blocked = full && !pinned
  return (
    <button
      type="button"
      className={`pin-button${pinned ? ' pinned' : ''}`}
      aria-pressed={pinned}
      aria-label={`${t('split.pin')}: ${sessionName(s)}`}
      title={blocked ? t('split.limit', { max: String(MAX_PINNED) }) : pinned ? t('split.unpin') : t('split.pin')}
      disabled={blocked}
      onClick={onToggle}
    >
      <Icon name="columns" size={14} />
    </button>
  )
}
