import { cleanup, renderHook } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Session, Status } from './api/types.ts'
import { useLang } from './i18n/index.ts'
import { requestNotificationPermission, trackWaiting, useWaitingNotifications } from './notify.ts'

function session(id: string, status: Status, over: Partial<Session> = {}): Session {
  return {
    id,
    project_id: null,
    workspace: 'C:/work/app',
    branch: null,
    origin: { kind: 'observed' },
    status,
    current_activity: null,
    last_prompt: null,
    pending: null,
    stale: false,
    started_at: '2026-11-10T00:00:00Z',
    updated_at: '2026-11-10T00:00:00Z',
    ...over,
  }
}

/** 테스트용 Notification. 만들어진 알림을 모은다. */
class FakeNotification {
  static permission: NotificationPermission = 'granted'
  static created: { title: string; options?: NotificationOptions }[] = []
  static requestPermission = vi.fn(() => Promise.resolve<NotificationPermission>('granted'))
  onclick: (() => void) | null = null
  constructor(title: string, options?: NotificationOptions) {
    FakeNotification.created.push({ title, options })
  }
  close() {}
}

beforeEach(() => {
  useLang.getState().setLang('en')
  FakeNotification.permission = 'granted'
  FakeNotification.created = []
  FakeNotification.requestPermission.mockClear()
  vi.stubGlobal('Notification', FakeNotification)
  vi.spyOn(document, 'hasFocus').mockReturnValue(false)
})
afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('trackWaiting', () => {
  it('reports sessions only when they enter a waiting status', () => {
    const seen = new Map<string, Status>()
    expect(trackWaiting(seen, [session('a', 'working')])).toEqual([])
    expect(trackWaiting(seen, [session('a', 'needs_permission')]).map((s) => s.id)).toEqual(['a'])
    // 같은 상태가 다시 와도(스냅샷, 재연결) 다시 알리지 않는다
    expect(trackWaiting(seen, [session('a', 'needs_permission')])).toEqual([])
    // 대기 상태끼리 바뀌면 다시 알린다
    expect(trackWaiting(seen, [session('a', 'needs_input')]).map((s) => s.id)).toEqual(['a'])
    expect(trackWaiting(seen, [session('a', 'working')])).toEqual([])
    expect(trackWaiting(seen, [session('a', 'needs_permission')]).map((s) => s.id)).toEqual(['a'])
  })

  it('keys owned sessions by tag so an id change does not notify twice', () => {
    const seen = new Map<string, Status>()
    const owned = (id: string) => session(id, 'needs_input', { origin: { kind: 'owned', tag: 'tag-1' } })
    expect(trackWaiting(seen, [owned('tag-1')])).toHaveLength(1)
    expect(trackWaiting(seen, [])).toEqual([])
    expect(trackWaiting(seen, [owned('claude-1')])).toEqual([])
  })
})

describe('useWaitingNotifications', () => {
  it('notifies once when a session starts waiting', () => {
    const asking = session('abcdef1234567890', 'needs_permission', {
      pending: { kind: 'permission', request_id: 'r1', tool_name: 'Bash', summary: 'Bash: npm install' },
    })
    const { rerender } = renderHook(({ list }) => useWaitingNotifications(list), {
      initialProps: { list: [session('abcdef1234567890', 'working')] },
    })
    expect(FakeNotification.created).toHaveLength(0)
    rerender({ list: [asking] })
    rerender({ list: [{ ...asking, updated_at: 'later' }] })
    expect(FakeNotification.created).toHaveLength(1)
    expect(FakeNotification.created[0].title).toBe('app · abcdef12 needs permission')
    expect(FakeNotification.created[0].options?.body).toBe('Bash: npm install')
  })

  it('notifies for input requests with the question', () => {
    renderHook(() =>
      useWaitingNotifications([session('s1', 'needs_input', { pending: { kind: 'input', message: 'Which DB?' } })]),
    )
    expect(FakeNotification.created[0].title).toMatch(/waiting for your input/)
    expect(FakeNotification.created[0].options?.body).toBe('Which DB?')
  })

  it('stays quiet while the board window has focus', () => {
    vi.spyOn(document, 'hasFocus').mockReturnValue(true)
    renderHook(() => useWaitingNotifications([session('s1', 'needs_input')]))
    expect(FakeNotification.created).toHaveLength(0)
  })

  it('gives up quietly when permission is denied or the API is missing', () => {
    FakeNotification.permission = 'denied'
    renderHook(() => useWaitingNotifications([session('s1', 'needs_input')]))
    expect(FakeNotification.created).toHaveLength(0)
    cleanup()

    vi.stubGlobal('Notification', undefined)
    expect(() => renderHook(() => useWaitingNotifications([session('s2', 'needs_input')]))).not.toThrow()
  })

  it('does not break when creating the notification throws', () => {
    vi.stubGlobal(
      'Notification',
      Object.assign(
        function Broken() {
          throw new Error('Illegal constructor')
        },
        { permission: 'granted' },
      ),
    )
    expect(() => renderHook(() => useWaitingNotifications([session('s1', 'needs_input')]))).not.toThrow()
  })

  it('asks for permission on the first user interaction only', () => {
    FakeNotification.permission = 'default'
    renderHook(() => useWaitingNotifications([]))
    expect(FakeNotification.requestPermission).not.toHaveBeenCalled()
    window.dispatchEvent(new Event('pointerdown'))
    window.dispatchEvent(new Event('keydown'))
    expect(FakeNotification.requestPermission).toHaveBeenCalledTimes(1)
  })
})

describe('requestNotificationPermission', () => {
  it('does nothing once the user has decided', () => {
    FakeNotification.permission = 'denied'
    requestNotificationPermission()
    expect(FakeNotification.requestPermission).not.toHaveBeenCalled()
  })

  it('swallows a rejected permission request', async () => {
    FakeNotification.permission = 'default'
    FakeNotification.requestPermission.mockReturnValueOnce(Promise.reject(new Error('blocked')))
    expect(() => requestNotificationPermission()).not.toThrow()
    await Promise.resolve()
  })
})
