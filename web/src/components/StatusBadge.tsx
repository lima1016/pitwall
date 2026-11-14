import type { Status } from '../api/types.ts'
import { useT } from '../i18n/index.ts'
import { Icon, type IconName } from './Icon.tsx'

// 상태는 색만으로 구분하지 않는다: 아이콘 + 라벨 텍스트 (DESIGN.md 8장).
const ICONS: Record<Status, IconName> = {
  starting: 'clock',
  working: 'play',
  needs_permission: 'alert-circle',
  needs_input: 'help-circle',
  idle: 'pause',
  ended: 'check-circle',
  failed: 'x-circle',
  stopped: 'square',
}

export function StatusBadge({ status }: { status: Status }) {
  const t = useT()
  return (
    <span className={`badge badge-${status}`} data-status={status}>
      <Icon name={ICONS[status]} size={12} />
      {t(`status.${status}`)}
    </span>
  )
}
