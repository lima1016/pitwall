import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api, getToken, HttpError, setToken, takeTokenFromLocation } from './client.ts'

function jsonResponse(status: number, body?: unknown): Response {
  return new Response(body === undefined ? null : JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

let fetchMock: ReturnType<typeof vi.fn>

beforeEach(() => {
  setToken('tok')
  fetchMock = vi.fn()
  vi.stubGlobal('fetch', fetchMock)
})
afterEach(() => {
  setToken('')
  window.sessionStorage.clear()
  window.location.hash = ''
  vi.unstubAllGlobals()
})

describe('token storage', () => {
  it('persists the token in sessionStorage so a reload keeps it', () => {
    setToken('persisted')
    expect(window.sessionStorage.getItem('pitwall.token')).toBe('persisted')
    expect(getToken()).toBe('persisted')
  })

  it('clearing the token removes it from sessionStorage', () => {
    setToken('x')
    setToken('')
    expect(window.sessionStorage.getItem('pitwall.token')).toBeNull()
  })

  it('takeTokenFromLocation falls back to sessionStorage when the hash is empty', () => {
    window.sessionStorage.setItem('pitwall.token', 'stored')
    setToken('') // 메모리는 비웠지만 sessionStorage에는 남아 있다
    window.sessionStorage.setItem('pitwall.token', 'stored')
    window.location.hash = ''
    expect(takeTokenFromLocation()).toBe('stored')
  })

  it('a token in the URL hash overwrites sessionStorage', () => {
    window.sessionStorage.setItem('pitwall.token', 'old')
    window.location.hash = '#token=abc123'
    expect(takeTokenFromLocation()).toBe('abc123')
    expect(window.sessionStorage.getItem('pitwall.token')).toBe('abc123')
    expect(window.location.hash).toBe('')
  })
})

describe('api.createSession', () => {
  it('posts the launch request with the token and returns the session', async () => {
    fetchMock.mockResolvedValue(jsonResponse(201, { id: 't1', origin: { kind: 'owned', tag: 't1' } }))
    const s = await api.createSession({ project_id: 'p1', location: 'new_worktree', branch: 'feat/x' })
    expect(s.id).toBe('t1')
    const [path, init] = fetchMock.mock.calls[0] as [string, RequestInit]
    expect(path).toBe('/api/sessions')
    expect(init.method).toBe('POST')
    expect((init.headers as Record<string, string>).Authorization).toBe('Bearer tok')
    expect(JSON.parse(String(init.body))).toEqual({
      project_id: 'p1',
      location: 'new_worktree',
      branch: 'feat/x',
    })
  })

  it('surfaces the server error message', async () => {
    fetchMock.mockResolvedValue(jsonResponse(422, { error: "fatal: 'x' already exists" }))
    const err = await api
      .createSession({ project_id: 'p1', location: 'new_worktree', branch: 'x' })
      .catch((e: unknown) => e)
    expect(err).toBeInstanceOf(HttpError)
    expect((err as HttpError).status).toBe(422)
    expect((err as HttpError).message).toBe("fatal: 'x' already exists")
  })
})

describe('api.answerPermission', () => {
  it('posts the decision to the permission endpoint and accepts 204', async () => {
    fetchMock.mockResolvedValue(new Response(null, { status: 204 }))
    await expect(
      api.answerPermission('tag/1', { request_id: 'r1', decision: 'deny', message: 'use npm ci' }),
    ).resolves.toBeUndefined()
    const [path, init] = fetchMock.mock.calls[0] as [string, RequestInit]
    expect(path).toBe('/api/sessions/tag%2F1/permission')
    expect(init.method).toBe('POST')
    expect(JSON.parse(String(init.body))).toEqual({
      request_id: 'r1',
      decision: 'deny',
      message: 'use npm ci',
    })
  })

  it('rejects with the status when the request is gone', async () => {
    fetchMock.mockResolvedValue(jsonResponse(404, { error: 'permission request not found' }))
    const err = await api
      .answerPermission('s1', { request_id: 'r1', decision: 'allow' })
      .catch((e: unknown) => e)
    expect((err as HttpError).status).toBe(404)
    expect((err as HttpError).message).toBe('permission request not found')
  })
})

describe('api.stopSession', () => {
  it('posts to the stop endpoint and accepts 204', async () => {
    fetchMock.mockResolvedValue(new Response(null, { status: 204 }))
    await expect(api.stopSession('a/b')).resolves.toBeUndefined()
    expect(fetchMock.mock.calls[0][0]).toBe('/api/sessions/a%2Fb/stop')
    expect((fetchMock.mock.calls[0][1] as RequestInit).method).toBe('POST')
  })

  it('rejects observed sessions with the server message', async () => {
    fetchMock.mockResolvedValue(jsonResponse(400, { error: 'not an owned session' }))
    await expect(api.stopSession('obs')).rejects.toThrow('not an owned session')
  })
})

describe('api.dismissSession', () => {
  it('deletes the session and accepts 204', async () => {
    fetchMock.mockResolvedValue(new Response(null, { status: 204 }))
    await expect(api.dismissSession('a/b')).resolves.toBeUndefined()
    expect(fetchMock.mock.calls[0][0]).toBe('/api/sessions/a%2Fb')
    expect((fetchMock.mock.calls[0][1] as RequestInit).method).toBe('DELETE')
  })
})

describe('memory and git', () => {
  it('reads the memory listing of a project', async () => {
    const listing = { files: [{ path: 'CLAUDE.md', content: '# hi', hash: 'h1' }], skipped: [] }
    fetchMock.mockResolvedValue(jsonResponse(200, listing))
    await expect(api.memory('p 1')).resolves.toEqual(listing)
    expect(fetchMock.mock.calls[0][0]).toBe('/api/projects/p%201/memory')
  })

  it('puts a memory file with its base hash', async () => {
    fetchMock.mockResolvedValue(jsonResponse(200, { path: 'CLAUDE.md', hash: 'h2' }))
    await expect(api.saveMemory('p1', { path: 'CLAUDE.md', content: 'x', base_hash: 'h1' })).resolves.toEqual({
      path: 'CLAUDE.md',
      hash: 'h2',
    })
    const init = fetchMock.mock.calls[0][1] as RequestInit
    expect(init.method).toBe('PUT')
    expect(JSON.parse(String(init.body))).toEqual({ path: 'CLAUDE.md', content: 'x', base_hash: 'h1' })
  })

  it('keeps the conflict body so the current hash can be read', async () => {
    fetchMock.mockResolvedValue(jsonResponse(409, { error: 'file changed since it was read', current_hash: 'h3' }))
    const err: unknown = await api
      .saveMemory('p1', { path: 'CLAUDE.md', content: 'x', base_hash: 'h1' })
      .catch((e: unknown) => e)
    expect(err).toBeInstanceOf(HttpError)
    const http = err as HttpError
    expect(http.status).toBe(409)
    expect(http.message).toBe('file changed since it was read')
    expect(http.body).toEqual({ error: 'file changed since it was read', current_hash: 'h3' })
  })

  it('reads the git summary of a project', async () => {
    const summary = { branch: 'main', worktrees: [], changed_files: 0, recent_commits: [] }
    fetchMock.mockResolvedValue(jsonResponse(200, summary))
    await expect(api.git('p1')).resolves.toEqual(summary)
    expect(fetchMock.mock.calls[0][0]).toBe('/api/projects/p1/git')
  })
})

describe('usage', () => {
  it('reads the usage of a project', async () => {
    const usage = { total_cost_usd: 1.5, by_model: [], sessions: [] }
    fetchMock.mockResolvedValue(jsonResponse(200, usage))
    await expect(api.usage('p 1')).resolves.toEqual(usage)
    expect(fetchMock.mock.calls[0][0]).toBe('/api/projects/p%201/usage')
  })

  it('rejects with HttpError when the project is unknown', async () => {
    fetchMock.mockResolvedValue(jsonResponse(404, { error: 'project not found' }))
    await expect(api.usage('nope')).rejects.toMatchObject({ status: 404, message: 'project not found' })
  })
})

describe('discover', () => {
  it('reads project candidates with the token', async () => {
    const found = [{ path: 'C:/git/app', name: 'app' }]
    fetchMock.mockResolvedValue(jsonResponse(200, found))
    await expect(api.discover()).resolves.toEqual(found)
    const [path, init] = fetchMock.mock.calls[0] as [string, RequestInit]
    expect(path).toBe('/api/discover')
    expect(init.method).toBe('GET')
    expect((init.headers as Record<string, string>).Authorization).toBe('Bearer tok')
  })

  it('rejects with HttpError on a server failure', async () => {
    fetchMock.mockResolvedValue(jsonResponse(500, { error: 'internal error' }))
    await expect(api.discover()).rejects.toMatchObject({ status: 500, message: 'internal error' })
  })
})
