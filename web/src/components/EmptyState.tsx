import type { ReactNode } from 'react'
import { Icon, type IconName } from './Icon.tsx'

interface Props {
  icon: IconName
  title: string
  description?: string
  /** 행동 버튼 등. 없으면 안내만 보인다 */
  action?: ReactNode
  /** 카드 안처럼 좁은 곳에서 쓰는 작은 모양 */
  compact?: boolean
}

/** 텅 빈 화면용: 흐린 아이콘 + 제목 + 설명 + (선택) 행동 (DESIGN.md 8장) */
export function EmptyState({ icon, title, description, action, compact }: Props) {
  return (
    <div className={`empty-state${compact ? ' compact' : ''}`}>
      <Icon name={icon} size={compact ? 32 : 48} strokeWidth={1.3} />
      <p className="empty-title">{title}</p>
      {description && <p className="empty-desc">{description}</p>}
      {action && <div className="empty-action">{action}</div>}
    </div>
  )
}
