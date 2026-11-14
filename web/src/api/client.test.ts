import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api, HttpError, setToken } from './client.ts'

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
  vi.unstubAllGlobals()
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
