import { useEffect, useRef, useState } from 'react'
import { api, HttpError } from '../api/client.ts'
import type { MemoryFile, MemoryListing, MemorySave, MemorySaved } from '../api/types.ts'
import { useT, type MessageKey } from '../i18n/index.ts'
import { EmptyState } from './EmptyState.tsx'
import { Icon } from './Icon.tsx'

interface Props {
  projectId: string
  /** `memory.changed` 수. 바뀌면 목록을 다시 읽는다 */
  revision: number
  /** 테스트에서 바꿔 끼운다 */
  load?: (projectId: string) => Promise<MemoryListing>
  save?: (projectId: string, body: MemorySave) => Promise<MemorySaved>
}

/** 편집 중인 내용. `base`는 편집을 시작한 내용의 해시 (`PUT`의 `base_hash`) */
interface Edit {
  path: string
  base: string | null
  content: string
}

/** 409 충돌. `latest`가 null이면 파일이 지워졌다 */
interface Conflict {
  path: string
  latest: MemoryFile | null
}

const SKIP_REASON: Record<string, MessageKey> = {
  binary: 'memory.skip.binary',
  too_large: 'memory.skip.too_large',
}

const message = (e: unknown) => (e instanceof Error ? e.message : String(e))

function withFile(l: MemoryListing, f: MemoryFile): MemoryListing {
  const exists = l.files.some((x) => x.path === f.path)
  return { ...l, files: exists ? l.files.map((x) => (x.path === f.path ? f : x)) : [...l.files, f] }
}

/**
 * 프로젝트 메모리 파일 보기와 편집 (DESIGN.md 6.1 메모리 API, 8장 오른쪽 패널).
 *
 * "방금 변경됨": `memory.changed`에는 해시가 없으므로 목록을 다시 읽어 마지막으로 본(또는 직접 저장한)
 * 해시와 비교한다. 같으면 내 저장이 만든 이벤트라 표시하지 않는다. 저장 요청 중인 파일은 건너뛰고
 * 저장 응답이 오면 그 해시로 판단한다 (13장 결정 기록).
 */
export function MemoryPanel({ projectId, revision, load = api.memory, save = api.saveMemory }: Props) {
  const t = useT()
  const [listing, setListing] = useState<MemoryListing | null>(null)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [selected, setSelected] = useState<string | null>(null)
  const [edit, setEdit] = useState<Edit | null>(null)
  const [changed, setChanged] = useState<ReadonlySet<string>>(new Set())
  const [saving, setSaving] = useState(false)
  const [saveError, setSaveError] = useState<string | null>(null)
  const [conflict, setConflict] = useState<Conflict | null>(null)

  // 마지막으로 본(또는 직접 저장한) 해시. "방금 변경됨" 판단 기준
  const known = useRef<Map<string, string> | null>(null)
  // 저장 요청 중인 파일. 그 사이 다시 읽은 해시로는 판단하지 않는다
  const savingPaths = useRef(new Set<string>())
  // 비동기 저장이 끝났을 때 볼 최신 목록
  const latest = useRef<MemoryListing | null>(null)

  /** 새 목록을 반영하고, 아는 해시와 다른 파일에 "방금 변경됨"을 붙인다 */
  const apply = (next: MemoryListing) => {
    latest.current = next
    const first = known.current === null
    const hashes = known.current ?? new Map<string, string>()
    known.current = hashes
    const flagged: string[] = []
    const present = new Set(next.files.map((f) => f.path))
    for (const f of next.files) {
      if (savingPaths.current.has(f.path)) continue
      if (!first && hashes.get(f.path) !== f.hash) flagged.push(f.path)
      hashes.set(f.path, f.hash)
    }
    for (const path of [...hashes.keys()]) {
      if (!present.has(path) && !savingPaths.current.has(path)) hashes.delete(path)
    }
    setListing(next)
    setLoadError(null)
    setChanged((prev) => {
      const next = new Set([...prev, ...flagged].filter((p) => present.has(p)))
      return next.size === prev.size && [...next].every((p) => prev.has(p)) ? prev : next
    })
  }

  // 처음, 그리고 `memory.changed`가 올 때마다 다시 읽는다. 늦게 온 이전 응답은 버린다.
  useEffect(() => {
    let cancelled = false
    load(projectId).then(
      (next) => {
        if (!cancelled) apply(next)
      },
      (e: unknown) => {
        if (!cancelled) setLoadError(message(e))
      },
    )
    return () => {
      cancelled = true
    }
    // revision은 다시 읽는 계기로만 쓴다. apply는 ref와 setState만 다뤄 의존성에 넣지 않는다.
  }, [projectId, revision, load])

  const current = selected ?? listing?.files[0]?.path ?? null
  const file = listing?.files.find((f) => f.path === current) ?? null
  const editing = edit !== null && edit.path === current
  const text = editing ? edit.content : (file?.content ?? '')

  const unflag = (path: string) =>
    setChanged((prev) => {
      if (!prev.has(path)) return prev
      const next = new Set(prev)
      next.delete(path)
      return next
    })

  const choose = (path: string) => {
    if (edit && edit.path !== path && !window.confirm(t('memory.discardConfirm', { path: edit.path }))) return
    if (edit?.path !== path) setEdit(null)
    if (conflict?.path !== path) setConflict(null)
    setSaveError(null)
    setSelected(path)
    unflag(path)
  }

  const change = (content: string) => {
    if (current === null) return
    setEdit((prev) =>
      prev && prev.path === current ? { ...prev, content } : { path: current, base: file?.hash ?? null, content },
    )
    setSaveError(null)
  }

  const revert = () => {
    setEdit(null)
    setConflict(null)
    setSaveError(null)
  }

  const store = async (target: Edit) => {
    const { path, content, base } = target
    savingPaths.current.add(path)
    setSaving(true)
    setSaveError(null)
    try {
      const res = await save(projectId, { path, content, base_hash: base })
      savingPaths.current.delete(path)
      const seen = latest.current?.files.find((f) => f.path === path)?.hash
      if (seen !== undefined && seen !== base && seen !== res.hash) {
        // 저장 사이에 다른 곳에서 또 바꿨다. 그 내용을 보이고 표시한다.
        known.current?.set(path, seen)
        setChanged((prev) => new Set(prev).add(path))
      } else {
        known.current?.set(path, res.hash)
        const next = withFile(latest.current ?? { files: [], skipped: [] }, { path, content, hash: res.hash })
        latest.current = next
        setListing(next)
      }
      setEdit((prev) => (prev && prev.path === path && prev.content === content ? null : prev))
      setConflict(null)
    } catch (e) {
      savingPaths.current.delete(path)
      if (e instanceof HttpError && e.status === 409) {
        // 덮어쓰지 않는다. 최신 내용을 다시 읽어 보여 주고 사용자가 고른다.
        try {
          const next = await load(projectId)
          apply(next)
          setConflict({ path, latest: next.files.find((f) => f.path === path) ?? null })
        } catch (err) {
          setSaveError(t('memory.saveFailed', { message: message(err) }))
        }
      } else {
        setSaveError(t('memory.saveFailed', { message: message(e) }))
      }
    } finally {
      setSaving(false)
    }
  }

  const loadLatest = () => {
    if (!conflict) return
    setEdit(null)
    setConflict(null)
    unflag(conflict.path)
  }

  const overwrite = () => {
    if (!conflict || !edit || edit.path !== conflict.path) return
    const target = { ...edit, base: conflict.latest?.hash ?? null }
    setEdit(target)
    unflag(conflict.path)
    void store(target)
  }

  if (loadError && !listing) {
    return (
      <p className="error" role="alert">
        {t('memory.loadFailed', { message: loadError })}
      </p>
    )
  }
  if (!listing) return <p className="muted">{t('memory.loading')}</p>

  const showConflict = conflict !== null && conflict.path === current

  return (
    <div className="memory-panel">
      {listing.files.length === 0 ? (
        <EmptyState icon="file-text" title={t('memory.empty.title')} description={t('memory.empty')} compact />
      ) : (
        <ul className="memory-files" aria-label={t('memory.files')}>
          {listing.files.map((f) => (
            <li key={f.path}>
              <button type="button" aria-current={f.path === current} onClick={() => choose(f.path)}>
                <Icon name="file-text" size={14} className="file-icon" />
                <code>{f.path}</code>
                {changed.has(f.path) && <span className="memory-changed">{t('memory.changed')}</span>}
              </button>
            </li>
          ))}
        </ul>
      )}

      {listing.skipped.length > 0 && (
        <>
          <h3 id="memory-skipped" className="panel-heading">
            {t('memory.skipped')}
          </h3>
          <ul className="git-list" aria-labelledby="memory-skipped">
            {listing.skipped.map((s) => (
              <li key={s.path}>
                <code>{s.path}</code>
                <span className="muted">{SKIP_REASON[s.reason] ? t(SKIP_REASON[s.reason]) : s.reason}</span>
              </li>
            ))}
          </ul>
        </>
      )}

      {current !== null && (file || editing) && (
        <>
          <textarea
            className="memory-editor"
            aria-label={t('memory.editor', { path: current })}
            value={text}
            spellCheck={false}
            onChange={(e) => change(e.target.value)}
          />
          {showConflict && (
            <div className="memory-conflict" role="alert">
              <span>{conflict.latest ? t('memory.conflict') : t('memory.conflictDeleted')}</span>
              {conflict.latest && (
                <>
                  <span className="card-label">{t('memory.latest')}</span>
                  <pre>{conflict.latest.content}</pre>
                </>
              )}
              <div className="memory-actions">
                <button type="button" className="secondary" disabled={saving} onClick={loadLatest}>
                  {t('memory.loadLatest')}
                </button>
                <button type="button" className="danger" disabled={saving} onClick={overwrite}>
                  {t('memory.overwrite')}
                </button>
              </div>
            </div>
          )}
          {saveError && (
            <p className="error" role="alert">
              {saveError}
            </p>
          )}
          <div className="memory-actions">
            <button type="button" className="secondary" disabled={!editing || saving} onClick={revert}>
              {t('memory.revert')}
            </button>
            <button
              type="button"
              className="primary"
              disabled={!editing || saving || showConflict}
              onClick={() => edit && void store(edit)}
            >
              {saving ? t('memory.saving') : t('memory.save')}
            </button>
          </div>
        </>
      )}
    </div>
  )
}
