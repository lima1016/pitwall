import { useState } from 'react'
import type { ProjectSummary } from '../api/types.ts'
import { useT } from '../i18n/index.ts'
import { GitPanel } from './GitPanel.tsx'
import { Icon, type IconName } from './Icon.tsx'
import { MemoryPanel } from './MemoryPanel.tsx'

type Tab = 'memory' | 'git'
const TABS: readonly Tab[] = ['memory', 'git']
const TAB_ICONS: Record<Tab, IconName> = { memory: 'file-text', git: 'git-branch' }

interface Props {
  project: ProjectSummary
  /** 그 프로젝트의 `memory.changed` 수 */
  memoryRevision: number
  onClose: () => void
}

/** 오른쪽 패널: 프로젝트 하나의 [메모리] [Git] 탭 (DESIGN.md 8장) */
export function ProjectPanel({ project, memoryRevision, onClose }: Props) {
  const t = useT()
  const [tab, setTab] = useState<Tab>('memory')
  return (
    <aside className="project-panel" aria-label={t('panel.title', { name: project.name })}>
      <div className="panel-head">
        <h2 title={project.path}>{project.name}</h2>
        <button type="button" className="panel-close" aria-label={t('panel.close')} title={t('panel.close')} onClick={onClose}>
          <Icon name="x" size={16} />
        </button>
      </div>
      <div className="tabs" role="tablist">
        {TABS.map((id) => (
          <button
            key={id}
            type="button"
            role="tab"
            id={`panel-tab-${id}`}
            aria-selected={tab === id}
            aria-controls={`panel-${id}`}
            onClick={() => setTab(id)}
          >
            <Icon name={TAB_ICONS[id]} size={14} />
            {t(`panel.${id}`)}
          </button>
        ))}
      </div>
      {/* 탭을 오가도 편집 중인 메모리가 사라지지 않게 둘 다 두고 숨긴다 */}
      <div role="tabpanel" id="panel-memory" aria-labelledby="panel-tab-memory" hidden={tab !== 'memory'}>
        <MemoryPanel projectId={project.id} revision={memoryRevision} />
      </div>
      <div role="tabpanel" id="panel-git" aria-labelledby="panel-tab-git" hidden={tab !== 'git'}>
        {tab === 'git' && <GitPanel projectId={project.id} />}
      </div>
    </aside>
  )
}
