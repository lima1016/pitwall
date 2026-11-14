import { useState, type FormEvent, type KeyboardEvent } from 'react'
import { api } from '../api/client.ts'
import type { CreateSessionRequest, Location, ProjectSummary, Session } from '../api/types.ts'
import { useT } from '../i18n/index.ts'
import { commandPreview, defaultBranch, emptyForm, LOCATIONS, toRequest, validate, type LaunchForm } from '../launch.ts'

interface Props {
  projects: ProjectSummary[]
  /** 처음 고를 프로젝트. 없으면 첫 번째 */
  defaultProjectId?: string
  onClose: () => void
  onCreated: (session: Session) => void
  /** 테스트에서 바꿔 끼운다 */
  create?: (req: CreateSessionRequest) => Promise<Session>
  /** 브랜치 기본값의 시각. 테스트에서 바꿔 끼운다 */
  now?: () => Date
}

const systemNow = () => new Date()

/** 새 세션 창 (DESIGN.md 4.6, 8장) */
export function NewSessionDialog({
  projects,
  defaultProjectId,
  onClose,
  onCreated,
  create = api.createSession,
  now = systemNow,
}: Props) {
  const t = useT()
  const initial = projects.find((p) => p.id === defaultProjectId)?.id ?? projects[0]?.id ?? ''
  // 처음 위치가 새 worktree라 브랜치 기본값을 바로 채운다. 사용자가 고칠 수 있다.
  const [form, setForm] = useState<LaunchForm>(() => emptyForm(initial, defaultBranch(now())))
  const [error, setError] = useState<string | null>(null)
  const [submitting, setSubmitting] = useState(false)
  const project = projects.find((p) => p.id === form.projectId)

  const update = (patch: Partial<LaunchForm>) => {
    setForm((f) => ({ ...f, ...patch }))
    setError(null)
  }

  // 새 worktree를 고를 때 브랜치 칸이 비어 있으면 기본값을 채운다. 적어 둔 이름은 그대로 둔다.
  const chooseLocation = (location: Location) => {
    const fill = location === 'new_worktree' && !form.branch.trim()
    update(fill ? { location, branch: defaultBranch(now()) } : { location })
  }

  const submit = async (e: FormEvent) => {
    e.preventDefault()
    if (!project || submitting) return
    const problem = validate(form)
    if (problem) {
      setError(t(problem))
      return
    }
    setSubmitting(true)
    setError(null)
    try {
      onCreated(await create(toRequest(form)))
    } catch (err) {
      setError(t('new.failed', { message: err instanceof Error ? err.message : String(err) }))
      setSubmitting(false)
    }
  }

  const onKeyDown = (e: KeyboardEvent) => {
    if (e.key === 'Escape') onClose()
  }

  return (
    <div className="dialog-backdrop">
      <form
        className="dialog"
        role="dialog"
        aria-modal="true"
        aria-labelledby="new-session-title"
        onSubmit={submit}
        onKeyDown={onKeyDown}
      >
        <h2 id="new-session-title">{t('new.title')}</h2>

        {projects.length === 0 ? (
          <p className="muted">{t('new.noProjects')}</p>
        ) : (
          <>
            <div className="field">
              <label htmlFor="new-project">{t('new.project')}</label>
              <select
                id="new-project"
                value={form.projectId}
                onChange={(e) => update({ projectId: e.target.value })}
                autoFocus
              >
                {projects.map((p) => (
                  <option key={p.id} value={p.id}>
                    {p.name} ({p.path})
                  </option>
                ))}
              </select>
            </div>

            <fieldset className="field">
              <legend>{t('new.location')}</legend>
              <div className="radio-row">
                {LOCATIONS.map((loc) => (
                  <label key={loc}>
                    <input
                      type="radio"
                      name="location"
                      value={loc}
                      checked={form.location === loc}
                      onChange={() => chooseLocation(loc)}
                    />
                    {t(`new.loc.${loc}`)}
                  </label>
                ))}
              </div>
            </fieldset>

            {form.location === 'new_worktree' && (
              <div className="field">
                <label htmlFor="new-branch">{t('new.branch')}</label>
                <input
                  id="new-branch"
                  value={form.branch}
                  placeholder={t('new.branchPlaceholder')}
                  autoComplete="off"
                  spellCheck={false}
                  onChange={(e) => update({ branch: e.target.value })}
                />
              </div>
            )}
            {form.location === 'existing_worktree' && (
              <div className="field">
                <label htmlFor="new-worktree">{t('new.worktree')}</label>
                <input
                  id="new-worktree"
                  value={form.worktree}
                  placeholder={t('new.worktreePlaceholder')}
                  autoComplete="off"
                  spellCheck={false}
                  aria-describedby="new-worktree-hint"
                  onChange={(e) => update({ worktree: e.target.value })}
                />
                <p id="new-worktree-hint" className="card-hint">
                  {t('new.worktreeHint')}
                </p>
              </div>
            )}
            {form.location === 'main_folder' && <p className="notice-bar">{t('new.mainWarning')}</p>}

            <div className="field">
              <label htmlFor="new-prompt">{t('new.prompt')}</label>
              <textarea
                id="new-prompt"
                rows={3}
                value={form.prompt}
                placeholder={t('new.promptPlaceholder')}
                onChange={(e) => update({ prompt: e.target.value })}
              />
            </div>

            {project && (
              <div className="field">
                <span className="card-label">{t('new.preview')}</span>
                <pre className="preview" data-testid="command-preview">
                  <code>{commandPreview(project.path, form)}</code>
                </pre>
              </div>
            )}
          </>
        )}

        {error && (
          <p className="error" role="alert">
            {error}
          </p>
        )}

        <div className="dialog-actions">
          <button type="button" className="secondary" onClick={onClose}>
            {t('new.cancel')}
          </button>
          <button type="submit" className="primary" disabled={!project || submitting}>
            {submitting ? t('new.submitting') : t('new.submit')}
          </button>
        </div>
      </form>
    </div>
  )
}
