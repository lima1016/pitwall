import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { setToken } from '../api/client.ts'
import type { DiscoverCandidate } from '../api/types.ts'
import { useLang } from '../i18n/index.ts'
import { AddProjectDialog } from './AddProjectDialog.tsx'

afterEach(() => {
  cleanup()
  setToken('')
  vi.unstubAllGlobals()
})
beforeEach(() => {
  useLang.getState().setLang('en')
  setToken('tok')
})

const found: DiscoverCandidate[] = [
  { path: 'C:/git/alpha', name: 'alpha' },
  { path: 'C:/Projects/work/Beta', name: 'Beta' },
  { path: 'C:/code/gamma', name: 'gamma' },
]

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

function setup(
  response: Response | Promise<Response> = json(200, found),
  onAdd: (path: string) => Promise<void> = vi.fn(() => Promise.resolve()),
) {
  const fetchMock = vi.fn(() => Promise.resolve(response))
  vi.stubGlobal('fetch', fetchMock)
  const props = { onAdd: vi.fn(onAdd), onClose: vi.fn() }
  render(<AddProjectDialog {...props} />)
  return { ...props, fetchMock }
}

const option = (name: string) => screen.findByRole('button', { name: new RegExp(`^${name}\\b`) })

describe('AddProjectDialog', () => {
  it('asks the server for candidates and shows a loading state first', async () => {
    const { fetchMock } = setup()
    expect(screen.getByRole('dialog', { name: 'Add project' })).toBeTruthy()
    expect(screen.getByText('Searching…')).toBeTruthy()
    await option('alpha')
    expect(screen.queryByText('Searching…')).toBeNull()
    const [path, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit]
    expect(path).toBe('/api/discover')
    expect(init.method).toBe('GET')
  })

  it('lists name and path of every candidate', async () => {
    setup()
    const alpha = await option('alpha')
    expect(alpha.textContent).toContain('C:/git/alpha')
    expect(await option('Beta')).toBeTruthy()
    expect(await option('gamma')).toBeTruthy()
  })

  it('filters by name or path while typing, ignoring case', async () => {
    setup()
    await option('alpha')
    const search = screen.getByRole('searchbox', { name: 'Search repositories' })

    fireEvent.change(search, { target: { value: 'BETA' } })
    expect(screen.queryByRole('button', { name: /^alpha/ })).toBeNull()
    expect(screen.getByRole('button', { name: /^Beta/ })).toBeTruthy()

    // 경로로도 거른다
    fireEvent.change(search, { target: { value: 'c:/code' } })
    expect(screen.getByRole('button', { name: /^gamma/ })).toBeTruthy()
    expect(screen.queryByRole('button', { name: /^Beta/ })).toBeNull()
  })

  it('registers the chosen path right away and closes', async () => {
    const { onAdd, onClose } = setup()
    fireEvent.click(await option('Beta'))
    expect(onAdd).toHaveBeenCalledWith('C:/Projects/work/Beta')
    await vi.waitFor(() => expect(onClose).toHaveBeenCalledTimes(1))
  })

  it('stays open and shows the server error when registering fails', async () => {
    const { onClose } = setup(
      json(200, found),
      () => Promise.reject(new Error('already registered')),
    )
    fireEvent.click(await option('alpha'))
    expect((await screen.findByRole('alert')).textContent).toBe('Could not add the project: already registered')
    expect(onClose).not.toHaveBeenCalled()
    // 다시 고를 수 있다
    expect((screen.getByRole('button', { name: /^alpha/ }) as HTMLButtonElement).disabled).toBe(false)
  })

  it('blocks a second pick while one is being registered', async () => {
    let finish: () => void = () => {}
    const { onAdd } = setup(json(200, found), () => new Promise<void>((resolve) => (finish = resolve)))
    fireEvent.click(await option('alpha'))
    fireEvent.click(screen.getByRole('button', { name: /^Beta/ }))
    expect(onAdd).toHaveBeenCalledTimes(1)
    await act(async () => finish())
  })

  it('shows an empty state when nothing was found', async () => {
    setup(json(200, []))
    expect(await screen.findByText('No repositories found')).toBeTruthy()
    expect(screen.queryByRole('searchbox')).toBeTruthy()
  })

  it('says so when the search matches nothing', async () => {
    setup()
    await option('alpha')
    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'zzz' } })
    expect(screen.getByText('No matches')).toBeTruthy()
  })

  it('shows a discovery failure but keeps manual entry usable', async () => {
    const { onAdd } = setup(json(500, { error: 'disk on fire' }))
    expect((await screen.findByRole('alert')).textContent).toBe('Could not search for repositories: disk on fire')
    fireEvent.click(screen.getByText('Enter a path instead'))
    fireEvent.change(screen.getByLabelText('Folder path'), { target: { value: 'D:/x' } })
    fireEvent.click(screen.getByRole('button', { name: 'Add' }))
    expect(onAdd).toHaveBeenCalledWith('D:/x')
  })

  describe('manual path entry', () => {
    it('is folded away by default', async () => {
      setup()
      await option('alpha')
      expect(screen.getByText('Enter a path instead').closest('details')?.open).toBe(false)
    })

    it('adds a trimmed path and closes', async () => {
      const { onAdd, onClose } = setup()
      await option('alpha')
      fireEvent.click(screen.getByText('Enter a path instead'))
      fireEvent.change(screen.getByLabelText('Folder path'), { target: { value: '  D:/other/app  ' } })
      fireEvent.click(screen.getByRole('button', { name: 'Add' }))
      expect(onAdd).toHaveBeenCalledWith('D:/other/app')
      await vi.waitFor(() => expect(onClose).toHaveBeenCalled())
    })

    it('ignores a blank path', async () => {
      const { onAdd } = setup()
      await option('alpha')
      fireEvent.click(screen.getByText('Enter a path instead'))
      fireEvent.change(screen.getByLabelText('Folder path'), { target: { value: '   ' } })
      fireEvent.click(screen.getByRole('button', { name: 'Add' }))
      expect(onAdd).not.toHaveBeenCalled()
    })

    it('shows the error and keeps the typed path when it fails', async () => {
      setup(json(200, found), () => Promise.reject(new Error('folder not found')))
      await option('alpha')
      fireEvent.click(screen.getByText('Enter a path instead'))
      const input = screen.getByLabelText('Folder path') as HTMLInputElement
      fireEvent.change(input, { target: { value: 'D:/nope' } })
      fireEvent.click(screen.getByRole('button', { name: 'Add' }))
      expect((await screen.findByRole('alert')).textContent).toContain('folder not found')
      expect(input.value).toBe('D:/nope')
    })
  })

  it('closes with Escape and with the close button', async () => {
    const { onClose } = setup()
    await option('alpha')
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    expect(onClose).toHaveBeenCalledTimes(1)
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Close' }))
    expect(onClose).toHaveBeenCalledTimes(2)
  })
})
