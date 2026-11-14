import type { CreateSessionRequest, Location } from './api/types.ts'
import type { MessageKey } from './i18n/index.ts'

/** 새 세션 창 입력값 (DESIGN.md 4.6, 8장) */
export interface LaunchForm {
  projectId: string
  location: Location
  branch: string
  worktree: string
  prompt: string
}

export const LOCATIONS: readonly Location[] = ['new_worktree', 'existing_worktree', 'main_folder']

export function emptyForm(projectId: string, branch = ''): LaunchForm {
  return { projectId, location: 'new_worktree', branch, worktree: '', prompt: '' }
}

const pad = (n: number) => String(n).padStart(2, '0')

/**
 * 새 worktree 브랜치 기본값 `session-YYYYMMDD-HHMMSS` (브라우저 현지 시각, DESIGN.md 8장).
 * 숫자와 `-`뿐이라 `git check-ref-format --branch`를 통과한다.
 */
export function defaultBranch(now: Date): string {
  const date = `${now.getFullYear()}${pad(now.getMonth() + 1)}${pad(now.getDate())}`
  const time = `${pad(now.getHours())}${pad(now.getMinutes())}${pad(now.getSeconds())}`
  return `session-${date}-${time}`
}

/** 서버 `git::default_worktree_dir`와 같은 규칙: 프로젝트 옆 `<프로젝트>-<브랜치 마지막 조각>` */
export function worktreeDir(projectPath: string, branch: string): string {
  const sep = projectPath.includes('\\') && !projectPath.includes('/') ? '\\' : '/'
  const trimmed = projectPath.replace(/[\\/]+$/, '')
  const cut = Math.max(trimmed.lastIndexOf('/'), trimmed.lastIndexOf('\\'))
  const parent = cut >= 0 ? trimmed.slice(0, cut) : ''
  const name = cut >= 0 ? trimmed.slice(cut + 1) : trimmed
  const last = branch.split('/').at(-1) ?? branch
  const dir = `${name}-${last}`
  return parent ? `${parent}${sep}${dir}` : dir
}

/**
 * 보내기 전 간단한 검사. 정식 검사(`git check-ref-format`, worktree 목록)는 서버가 한다.
 * 문제가 있으면 사전 키를 돌려준다.
 */
export function validate(form: LaunchForm): MessageKey | null {
  if (form.location === 'new_worktree') {
    const branch = form.branch.trim()
    if (!branch) return 'new.branchRequired'
    if (/\s/.test(branch)) return 'new.branchSpaces'
  }
  if (form.location === 'existing_worktree' && !form.worktree.trim()) return 'new.worktreeRequired'
  return null
}

export function toRequest(form: LaunchForm): CreateSessionRequest {
  const req: CreateSessionRequest = { project_id: form.projectId, location: form.location }
  if (form.location === 'new_worktree') req.branch = form.branch.trim()
  if (form.location === 'existing_worktree') req.worktree = form.worktree.trim()
  const prompt = form.prompt.trim()
  if (prompt) req.prompt = prompt
  return req
}

const quote = (s: string) => JSON.stringify(s)

/** 실행될 명령 미리보기. 보여 주기용이며 서버는 셸을 거치지 않고 직접 실행한다. */
export function commandPreview(projectPath: string, form: LaunchForm): string {
  const lines: string[] = []
  let cwd = projectPath
  if (form.location === 'new_worktree') {
    const branch = form.branch.trim() || '<branch>'
    cwd = worktreeDir(projectPath, branch)
    lines.push(`git -C ${quote(projectPath)} worktree add ${quote(cwd)} -b ${branch}`)
  } else if (form.location === 'existing_worktree') {
    cwd = form.worktree.trim() || '<worktree>'
  }
  lines.push(`cd ${quote(cwd)}`)
  const prompt = form.prompt.trim()
  lines.push(prompt ? `claude ${quote(prompt)}` : 'claude')
  return lines.join('\n')
}
