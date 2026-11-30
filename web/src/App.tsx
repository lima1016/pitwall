import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { api, getToken, HttpError, takeTokenFromLocation } from './api/client.ts'
import { ptyHub } from './api/pty.ts'
import { boardSocketUrl, connectBoard } from './api/socket.ts'
import type { Decision, ProjectSummary, Session } from './api/types.ts'
import { Dashboard } from './components/Dashboard.tsx'
import { EmptyState } from './components/EmptyState.tsx'
import { FocusView } from './components/FocusView.tsx'
import { Icon } from './components/Icon.tsx'
import { NewSessionDialog } from './components/NewSessionDialog.tsx'
import { ProjectPanel } from './components/ProjectPanel.tsx'
import { SessionCard } from './components/SessionCard.tsx'
import { Sidebar } from './components/Sidebar.tsx'
import { SplitView } from './components/SplitView.tsx'
import { TopBar, type View } from './components/TopBar.tsx'
import { translate, useLang, useT } from './i18n/index.ts'
import { emptyForm, toRequest } from './launch.ts'
import { useWaitingNotifications } from './notify.ts'
import {
  answerableRequestId,
  findByKey,
  isFinished,
  isOwned,
  isWaiting,
  MAX_PINNED,
  prunePinned,
  sameProject,
  sessionKey,
  sessionName,
} from './session.ts'
import { nextKey, useShortcuts } from './shortcuts.ts'
import { useTitleBadge } from './title.ts'
import { sortSessions, useBoard } from './store.ts'

const message = (e: unknown) => (e instanceof Error ? e.message : String(e))

/**
 * 크게 보기 중인 세션. owned 세션은 첫 hook에서 id가 바뀌며 `session.removed`와 `session.upserted`가
 * 따로 오므로, 그 사이에 잠깐 목록에서 빠져도 마지막으로 본 세션을 계속 보여 준다 (터미널이 끊기지 않게).
 */
function useFocusedSession(list: Session[], key: string | null): Session | undefined {
  const found = key === null ? undefined : findByKey(list, key)
  const [last, setLast] = useState<Session | undefined>(undefined)
  if (found && found !== last) setLast(found)
  if (found) return found
  if (key !== null && last && isOwned(last) && sessionKey(last) === key) return last
  return undefined
}

/**
 * 분할 보기에 고정한 세션들 (DESIGN.md 8장). 세션이 `session.removed`로 사라지거나 끝나면 고정에서 뺀다.
 * owned 세션은 첫 hook에서 id가 바뀌며 목록에서 잠깐 빠지므로, 마지막으로 본 세션을 그 틈에 대신 보여 주고
 * 고정도 풀지 않는다 (터미널이 끊기지 않게. `useFocusedSession`과 같은 이유).
 */
function usePinned(list: Session[]) {
  const [keys, setKeys] = useState<readonly string[]>([])
  // 마지막으로 본 owned 세션 (렌더 중 state 갱신: `useFocusedSession`과 같은 방식)
  const [lastOwned, setLastOwned] = useState<ReadonlyMap<string, Session>>(new Map())
  if (list.some((s) => isOwned(s) && lastOwned.get(sessionKey(s)) !== s)) {
    const next = new Map(lastOwned)
    for (const s of list) if (isOwned(s)) next.set(sessionKey(s), s)
    setLastOwned(next)
  }
  const panes = keys.flatMap((k) => {
    const s = findByKey(list, k) ?? lastOwned.get(k)
    return s && !isFinished(s) ? [s] : []
  })
  // 없어졌거나 끝난 세션은 고정에서 뺀다 (바뀐 게 없으면 같은 배열이라 다시 그리지 않는다)
  const pruned = prunePinned(keys, list, new Set(lastOwned.keys()))
  if (pruned !== keys) setKeys(pruned)
  const toggle = (key: string) =>
    setKeys((prev) => {
      if (prev.includes(key)) return prev.filter((k) => k !== key)
      return panes.length >= MAX_PINNED ? prev : [...prev, key]
    })
  const unpin = (key: string) => setKeys((prev) => prev.filter((k) => k !== key))
  return { panes, toggle, unpin }
}

export default function App() {
  const t = useT()
  const lang = useLang((s) => s.lang)
  const [token] = useState(() => takeTokenFromLocation() || getToken())
  const [error, setError] = useState<string | null>(null)
  const [actionError, setActionError] = useState<string | null>(null)
  const [focusKey, setFocusKey] = useState<string | null>(null)
  const [stopping, setStopping] = useState<ReadonlySet<string>>(new Set())
  const [dismissing, setDismissing] = useState<ReadonlySet<string>>(new Set())
  const [creating, setCreating] = useState(false)
  // 사이드바의 프로젝트별 [+]로 연 경우 그 프로젝트
  const [createFor, setCreateFor] = useState<string | undefined>(undefined)
  const openNewSession = (projectId?: string) => {
    setCreateFor(projectId)
    setCreating(true)
  }
  // 응답을 보내는 중인 권한 요청 id
  const [answering, setAnswering] = useState<ReadonlySet<string>>(new Set())
  const inFlight = useRef(new Set<string>())
  // 사용자가 [세션 중지]를 누른 세션 (sessionKey). 터미널 상태가 되면 자동으로 지운다.
  const autoDismiss = useRef(new Set<string>())
  // 키보드로 고른 대기 세션 (sessionKey)
  const [selectedKey, setSelectedKey] = useState<string | null>(null)
  // 오른쪽 패널(메모리/Git)이 열려 있는 프로젝트 id. 목록 필터(filter)와 따로 관리한다.
  const [panelProjectId, setPanelProjectId] = useState<string | null>(null)
  // 가운데 영역: 세션 보드 또는 사용량 대시보드 (DESIGN.md 8장)
  const [view, setView] = useState<View>('board')
  // 사이드바에서 프로젝트를 고르면 그 프로젝트의 세션을 보러 보드로 돌아온다
  const pickFilter = (f: string) => {
    setFilter(f)
    setView('board')
  }
  const { sessions, projects, connection, filter, memoryRevision } = useBoard()
  const { applyEvent, setSessions, setProjects, setConnection, setFilter } = useBoard()

  const refreshProjects = useCallback(async () => {
    try {
      setProjects(await api.projects())
    } catch (e) {
      setError(message(e))
    }
  }, [setProjects])

  useEffect(() => {
    document.documentElement.lang = lang
  }, [lang])

  useEffect(() => {
    if (!token) return
    api.projects().then(setProjects, (e: unknown) => setError(String(e)))
    api.sessions().then(
      (list) => {
        list.forEach((s) => ptyHub.noteSession(s))
        setSessions(list)
      },
      (e: unknown) => {
        setError(translate(useLang.getState().lang, 'board.loadFailed', { message: message(e) }))
      },
    )
    // 보드 이벤트와 터미널 입출력이 같은 /ws 연결을 쓴다 (DESIGN.md 6.2).
    const conn = connectBoard({
      url: boardSocketUrl(),
      token,
      onEvent: (msg) => {
        if (msg.type === 'pty.output') {
          ptyHub.handleOutput(msg)
          return
        }
        if (msg.type === 'session.upserted') ptyHub.noteSession(msg.session)
        applyEvent(msg)
      },
      onState: (state) => {
        setConnection(state)
        if (state === 'open') ptyHub.connected(conn.send)
        else ptyHub.disconnected()
      },
    })
    return () => {
      conn.close()
      ptyHub.disconnected()
    }
  }, [token, setProjects, setSessions, applyEvent, setConnection])

  const list = useMemo(() => sortSessions(Object.values(sessions)), [sessions])
  const visible = list.filter((s) =>
    filter === 'all' ? true : filter === 'unclassified' ? s.project_id === null : s.project_id === filter,
  )
  const projectName = (id: string | null) => projects.find((p) => p.id === id)?.name ?? null
  // 오른쪽 패널: [⋯] 메뉴로 연 프로젝트. 필터와 별개 상태이고 전체 보기에서만 보인다
  // (크게 보기는 터미널 폭 우선, DESIGN.md 8장). 등록 해제된 프로젝트면 find가 undefined라 저절로 닫힌다.
  const pin = usePinned(list)
  const pinnedKeys = pin.panes.map(sessionKey)
  const splitActive = pin.panes.length > 0
  const panelProject =
    focusKey === null && view === 'board' && !splitActive ? projects.find((p) => p.id === panelProjectId) : undefined
  const focused = useFocusedSession(list, focusKey)
  useWaitingNotifications(list)
  useTitleBadge(list.filter(isWaiting).length)

  // 추가 창용: 실패하면 던져서 창이 오류를 보여 주게 한다
  const registerProject = async (path: string) => {
    await api.addProject(path)
    await refreshProjects()
  }

  // 세션 카드의 "프로젝트로 등록"용: 오류는 사이드바에 보인다
  const addProject = async (path: string) => {
    setError(null)
    try {
      await registerProject(path)
    } catch (e) {
      setError(e instanceof HttpError ? e.message : String(e))
    }
  }

  const removeProject = async (p: ProjectSummary) => {
    if (!window.confirm(t('projects.removeConfirm', { name: p.name }))) return
    try {
      await api.removeProject(p.id)
      if (filter === p.id) setFilter('all')
      if (panelProjectId === p.id) setPanelProjectId(null)
      await refreshProjects()
    } catch (e) {
      setError(message(e))
    }
  }

  const stopSession = async (s: Session) => {
    if (!window.confirm(t('session.stopConfirm', { name: sessionName(s) }))) return
    // owned 세션은 tag로 부른다. 그 사이 id가 바뀌어도 서버가 찾는다.
    const key = sessionKey(s)
    setActionError(null)
    setStopping((prev) => new Set(prev).add(key))
    // 터미널 상태가 되면 카드도 지운다 (아래 effect). stop 응답 직후에는 아직 아닐 수 있어 상태 변화를 기다린다.
    autoDismiss.current.add(key)
    try {
      await api.stopSession(key)
    } catch (e) {
      autoDismiss.current.delete(key)
      setActionError(t('session.stopFailed', { message: message(e) }))
    } finally {
      setStopping((prev) => {
        const next = new Set(prev)
        next.delete(key)
        return next
      })
    }
  }

  /**
   * 끝난 세션을 보드에서 지운다. 카드는 서버의 `session.removed`로 사라진다.
   * owned 세션이 `/clear` 사이에 잠깐 끝난 상태로 보일 때 지우는 경합은 브라우저가 알 수 없어
   * 서버가 보낸 상태를 그대로 믿는다 (DESIGN.md 13장).
   */
  const dismissSession = async (s: Session) => {
    const key = sessionKey(s)
    setActionError(null)
    setDismissing((prev) => new Set(prev).add(key))
    try {
      await api.dismissSession(key)
      // 크게 보기로 보던 세션이면 보드로 돌아간다 (owned 세션은 마지막으로 본 모습이 남아 있어 직접 닫는다)
      setFocusKey((cur) => (cur === key ? null : cur))
    } catch (e) {
      setActionError(t('session.dismissFailed', { message: message(e) }))
    } finally {
      setDismissing((prev) => {
        const next = new Set(prev)
        next.delete(key)
        return next
      })
    }
  }

  // 중지를 누른 세션이 터미널 상태가 되면 자동으로 지운다. 스스로 끝난 세션은 대기 목록에 없어 건드리지 않는다.
  // 실패하면 배너만 띄우고 카드는 남아 기존 [×]로 지울 수 있다.
  useEffect(() => {
    for (const key of [...autoDismiss.current]) {
      const s = findByKey(list, key)
      if (s && isFinished(s)) {
        autoDismiss.current.delete(key)
        void dismissSession(s)
      }
    }
    // dismissSession은 매 렌더 새로 만들어지지만 동작은 같다. 목록이 바뀔 때만 확인하면 된다.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [list])

  /**
   * 권한 요청에 답한다. 요청 id 단위로 중복 전송을 막는다 (ref로 같은 렌더 안의 연속 클릭도 막음).
   * 성공하면 서버가 `session.upserted`로 카드를 갱신한다. 실패는 배너로 보여 준다.
   */
  const answerPermission = async (s: Session, decision: Decision, reason?: string) => {
    const requestId = answerableRequestId(s)
    if (!requestId || inFlight.current.has(requestId)) return
    inFlight.current.add(requestId)
    setAnswering((prev) => new Set(prev).add(requestId))
    setActionError(null)
    try {
      await api.answerPermission(sessionKey(s), {
        request_id: requestId,
        decision,
        ...(decision === 'deny' && reason ? { message: reason } : {}),
      })
    } catch (e) {
      setActionError(
        e instanceof HttpError && e.status === 404
          ? t('permission.gone')
          : t('permission.failed', { message: message(e) }),
      )
    } finally {
      inFlight.current.delete(requestId)
      setAnswering((prev) => {
        const next = new Set(prev)
        next.delete(requestId)
        return next
      })
    }
  }
  const isAnswering = (s: Session) => {
    const id = answerableRequestId(s)
    return id !== null && answering.has(id)
  }

  // 키보드 단축키 (DESIGN.md 8장). 전체 보기에서는 보이는 대기 카드 사이를 고르고,
  // 크게 보기에서는 대기 세션 사이를 오간다. a/d는 고른(또는 열린) 세션에 답한다.
  // 분할 보기에서는 끈다: 대상 세션이 화면에 없을 수 있어 실수로 답하는 일을 막는다 (DESIGN.md 8장).
  useShortcuts(!creating && view === 'board' && !splitActive, (shortcut) => {
    const inFocus = focusKey !== null
    if (shortcut === 'tabNext' || shortcut === 'tabPrev') {
      // 크게 보기에서만. 보드에서는 브라우저의 앞으로/뒤로 가기를 그대로 둔다.
      if (!inFocus || !focused) return false
      const keys = sameProject(list, focused).map(sessionKey)
      const key = nextKey(keys, focusKey, shortcut === 'tabNext' ? 1 : -1)
      if (key !== null) setFocusKey(key)
      return
    }
    if (shortcut === 'next' || shortcut === 'prev') {
      const keys = (inFocus ? list : visible).filter(isWaiting).map(sessionKey)
      const key = nextKey(keys, inFocus ? focusKey : selectedKey, shortcut === 'next' ? 1 : -1)
      if (key === null) return
      if (inFocus) setFocusKey(key)
      else setSelectedKey(key)
      return
    }
    const target = inFocus ? focused : selectedKey === null ? undefined : findByKey(visible, selectedKey)
    if (target) void answerPermission(target, shortcut === 'allow' ? 'allow' : 'deny')
  })

  // 고른 카드가 화면 밖이면 보이게 스크롤한다.
  useEffect(() => {
    if (selectedKey === null) return
    const s = findByKey(Object.values(useBoard.getState().sessions), selectedKey)
    const el = s && document.getElementById(`session-${s.id}`)
    el?.scrollIntoView?.({ block: 'nearest' })
  }, [selectedKey])

  // 새 세션은 WebSocket으로도 오지만, 응답을 바로 넣어 두면 곧장 크게 보기를 열 수 있다.
  const sessionCreated = (s: Session) => {
    setCreating(false)
    setView('board')
    ptyHub.noteSession(s)
    // 응답보다 첫 hook(id 변경)이 먼저 왔으면 옛 id로 다시 넣지 않는다 (카드 중복 방지).
    const known = findByKey(Object.values(useBoard.getState().sessions), sessionKey(s))
    if (!known) applyEvent({ type: 'session.upserted', session: s })
    setFocusKey(sessionKey(s))
  }

  // 사이드바 [▶]: 창 없이 메인 폴더에서 첫 지시 없이 시작한다 (DESIGN.md 8장). 오류는 사이드바가 보여 준다.
  const quickStart = async (projectId: string) => {
    sessionCreated(await api.createSession(toRequest({ ...emptyForm(projectId), location: 'main_folder' })))
  }

  if (!token) {
    return (
      <div className="app">
        <TopBar sessions={[]} connection="closed" />
        <main className="notice">
          <p>{t('auth.missing')}</p>
        </main>
      </div>
    )
  }

  const errorBanner = actionError && (
    <div className="error-banner" role="alert">
      <span>{actionError}</span>
      <button type="button" className="link" onClick={() => setActionError(null)}>
        {t('error.dismiss')}
      </button>
    </div>
  )

  return (
    <div className="app">
      <TopBar
        sessions={list}
        connection={connection}
        onNewSession={() => openNewSession()}
        view={view}
        onViewChange={setView}
        resumeSession={
          view === 'dashboard' && focused
            ? { name: sessionName(focused), onResume: () => setView('board') }
            : undefined
        }
      />
      {creating && (
        <NewSessionDialog
          projects={projects}
          defaultProjectId={createFor ?? focused?.project_id ?? (filter === 'all' ? undefined : filter)}
          onClose={() => setCreating(false)}
          onCreated={sessionCreated}
        />
      )}
      <div className={`layout${panelProject ? ' with-panel' : ''}`}>
        <Sidebar
          projects={projects}
          sessions={list}
          filter={filter}
          onFilter={pickFilter}
          onAdd={registerProject}
          onRemove={removeProject}
          onNewSession={openNewSession}
          onOpenPanel={setPanelProjectId}
          onQuickStart={quickStart}
          error={error}
        />
        <main className="board">
          {errorBanner}
          {view === 'dashboard' ? (
            <Dashboard projects={projects} sessions={list} />
          ) : splitActive ? (
            <SplitView
              panes={pin.panes}
              others={list.filter((s) => !isFinished(s) && !pinnedKeys.includes(sessionKey(s)))}
              connection={connection}
              stopping={stopping}
              isAnswering={isAnswering}
              onUnpin={pin.unpin}
              onPin={pin.toggle}
              onStop={stopSession}
              onAnswer={answerPermission}
            />
          ) : focusKey !== null ? (
            focused ? (
              <FocusView
                session={focused}
                sessions={list.some((s) => s === focused) ? list : [focused, ...list]}
                projectName={projectName(focused.project_id)}
                connection={connection}
                stopping={stopping.has(sessionKey(focused))}
                onBack={() => setFocusKey(null)}
                onSelect={setFocusKey}
                onStop={stopSession}
                onAnswer={answerPermission}
                answering={isAnswering(focused)}
                pinnedKeys={pinnedKeys}
                onTogglePin={pin.toggle}
              />
            ) : (
              <section className="focus">
                <button type="button" className="focus-back" onClick={() => setFocusKey(null)}>
                  <Icon name="arrow-left" size={14} />
                  {t('focus.back')}
                </button>
                <p className="muted empty">{t('focus.missing')}</p>
              </section>
            )
          ) : visible.length === 0 ? (
            <EmptyState
              icon="inbox"
              title={list.length === 0 ? t('board.empty.title') : t('board.emptyFiltered.title')}
              description={list.length === 0 ? t('board.empty') : t('board.emptyFiltered')}
              action={
                <button type="button" className="primary with-icon" onClick={() => openNewSession()}>
                  <Icon name="plus" size={14} />
                  {t('board.empty.action')}
                </button>
              }
            />
          ) : (
            <div className="grid">
              {visible.map((s) => (
                <div key={sessionKey(s)} id={`session-${s.id}`}>
                  <SessionCard
                    session={s}
                    projectName={projectName(s.project_id)}
                    onRegister={addProject}
                    onOpen={() => setFocusKey(sessionKey(s))}
                    onStop={stopSession}
                    stopping={stopping.has(sessionKey(s))}
                    onAnswer={answerPermission}
                    answering={isAnswering(s)}
                    selected={selectedKey === sessionKey(s) && isWaiting(s)}
                    onDismiss={dismissSession}
                    dismissing={dismissing.has(sessionKey(s))}
                    onTogglePin={() => pin.toggle(sessionKey(s))}
                    pinned={pinnedKeys.includes(sessionKey(s))}
                    pinFull={pinnedKeys.length >= MAX_PINNED}
                  />
                </div>
              ))}
            </div>
          )}
        </main>
        {panelProject && (
          // 프로젝트를 바꾸면 편집 상태와 아는 해시를 새로 시작한다
          <ProjectPanel
            key={panelProject.id}
            project={panelProject}
            memoryRevision={memoryRevision[panelProject.id] ?? 0}
            onClose={() => setPanelProjectId(null)}
          />
        )}
      </div>
    </div>
  )
}
