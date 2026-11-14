import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { HttpError } from '../api/client.ts'
import type { MemoryFile, MemoryListing, MemorySave, MemorySaved } from '../api/types.ts'
import { useLang } from '../i18n/index.ts'
import { MemoryPanel } from './MemoryPanel.tsx'

afterEach(cleanup)
beforeEach(() => useLang.getState().setLang('en'))

const file = (path: string, content: string, hash: string): MemoryFile => ({ path, content, hash })
const listing = (...files: MemoryFile[]): MemoryListing => ({ files, skipped: [] })

const base = () =>
  listing(file('CLAUDE.md', '# rules', 'h1'), file('.claude/notes.md', 'notes', 'n1'))

/** 서버 흉내: `files`를 바꾸면 다음 load가 그 내용을 돌려준다 */
function fakeServer(initial: MemoryListing = base()) {
  let current = initial
  const load = vi.fn((_id: string) => Promise.resolve(current))
  const save = vi.fn((_id: string, _body: MemorySave): Promise<MemorySaved> => Promise.reject(new Error('unset')))
  return {
    load,
    save,
    set: (next: MemoryListing) => {
      current = next
    },
  }
}

function setup(server = fakeServer(), revision = 0) {
  const view = render(<MemoryPanel projectId="p1" revision={revision} load={server.load} save={server.save} />)
  const bump = (r: number) =>
    view.rerender(<MemoryPanel projectId="p1" revision={r} load={server.load} save={server.save} />)
  return { ...view, bump }
}

const editor = () => screen.getByRole('textbox') as HTMLTextAreaElement
const fileButton = (path: string) => screen.getByRole('button', { name: new RegExp(`^${path.replace('.', '\\.')}`) })
const badges = () => screen.queryAllByText('Just changed')

describe('MemoryPanel', () => {
  it('lists memory files and skipped files and opens the first one', async () => {
    const server = fakeServer({
      files: [file('CLAUDE.md', '# rules', 'h1')],
      skipped: [
        { path: '.claude/logo.png', reason: 'binary' },
        { path: '.claude/big.md', reason: 'too_large' },
      ],
    })
    setup(server)
    expect((await screen.findByRole('textbox', { name: 'Contents of CLAUDE.md' })) as HTMLTextAreaElement).toBeTruthy()
    expect(editor().value).toBe('# rules')
    expect(server.load).toHaveBeenCalledWith('p1')
    const skipped = within(screen.getByRole('list', { name: 'Not shown' }))
    expect(skipped.getByText('.claude/logo.png').parentElement?.textContent).toContain('binary')
    expect(skipped.getByText('.claude/big.md').parentElement?.textContent).toContain('over 1 MiB')
    expect(badges()).toHaveLength(0)
  })

  it('says when the project has no memory files', async () => {
    setup(fakeServer(listing()))
    expect(await screen.findByText(/No memory files/)).toBeTruthy()
  })

  it('saves with the hash the edit started from', async () => {
    const server = fakeServer()
    server.save.mockImplementation(() => Promise.resolve({ path: 'CLAUDE.md', hash: 'h2' }))
    setup(server)
    await screen.findByRole('textbox')
    const saveButton = screen.getByRole('button', { name: 'Save' }) as HTMLButtonElement
    expect(saveButton.disabled).toBe(true)
    fireEvent.change(editor(), { target: { value: '# rules\nmore' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
    await vi.waitFor(() =>
      expect(server.save).toHaveBeenCalledWith('p1', { path: 'CLAUDE.md', content: '# rules\nmore', base_hash: 'h1' }),
    )
    await vi.waitFor(() => expect((screen.getByRole('button', { name: 'Save' }) as HTMLButtonElement).disabled).toBe(true))
    expect(editor().value).toBe('# rules\nmore')

    // 다음 저장은 새 해시에서 시작한다
    fireEvent.change(editor(), { target: { value: 'again' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
    await vi.waitFor(() => expect(server.save).toHaveBeenLastCalledWith('p1', { path: 'CLAUDE.md', content: 'again', base_hash: 'h2' }))
  })

  it('reverts unsaved edits', async () => {
    setup()
    await screen.findByRole('textbox')
    fireEvent.change(editor(), { target: { value: 'oops' } })
    fireEvent.click(screen.getByRole('button', { name: 'Revert' }))
    expect(editor().value).toBe('# rules')
  })

  it('marks a file changed by someone else after memory.changed and clears it when opened', async () => {
    const server = fakeServer()
    const { bump } = setup(server)
    await screen.findByRole('textbox')
    server.set(listing(file('CLAUDE.md', '# rules', 'h1'), file('.claude/notes.md', 'new notes', 'n2')))
    bump(1)
    await vi.waitFor(() => expect(badges()).toHaveLength(1))
    expect(fileButton('.claude/notes.md').textContent).toContain('Just changed')

    fireEvent.click(fileButton('.claude/notes.md'))
    expect(editor().value).toBe('new notes')
    expect(badges()).toHaveLength(0)
  })

  it('updates an unedited open file and keeps the edits of an edited one', async () => {
    const server = fakeServer()
    const { bump } = setup(server)
    await screen.findByRole('textbox')
    server.set(listing(file('CLAUDE.md', 'from session', 'h2'), file('.claude/notes.md', 'notes', 'n1')))
    bump(1)
    await vi.waitFor(() => expect(editor().value).toBe('from session'))

    fireEvent.change(editor(), { target: { value: 'my edit' } })
    server.set(listing(file('CLAUDE.md', 'from session again', 'h3'), file('.claude/notes.md', 'notes', 'n1')))
    bump(2)
    await vi.waitFor(() => expect(badges()).toHaveLength(1))
    expect(editor().value).toBe('my edit')
  })

  it('does not mark the change made by its own save', async () => {
    const server = fakeServer()
    server.save.mockImplementation((_id, body) => {
      server.set(listing(file('CLAUDE.md', body.content, 'h2'), file('.claude/notes.md', 'notes', 'n1')))
      return Promise.resolve({ path: 'CLAUDE.md', hash: 'h2' })
    })
    const { bump } = setup(server)
    await screen.findByRole('textbox')
    fireEvent.change(editor(), { target: { value: 'mine' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
    await vi.waitFor(() => expect(server.save).toHaveBeenCalled())
    await vi.waitFor(() => expect((screen.getByRole('button', { name: 'Save' }) as HTMLButtonElement).disabled).toBe(true))
    bump(1)
    await vi.waitFor(() => expect(server.load).toHaveBeenCalledTimes(2))
    await act(async () => {})
    expect(badges()).toHaveLength(0)
  })

  it('does not mark its own save when memory.changed arrives before the save response', async () => {
    const server = fakeServer()
    let respond: (r: MemorySaved) => void = () => {}
    server.save.mockImplementation((_id, body) => {
      server.set(listing(file('CLAUDE.md', body.content, 'h2'), file('.claude/notes.md', 'notes', 'n1')))
      return new Promise((resolve) => (respond = resolve))
    })
    const { bump } = setup(server)
    await screen.findByRole('textbox')
    fireEvent.change(editor(), { target: { value: 'mine' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
    await vi.waitFor(() => expect(server.save).toHaveBeenCalled())
    bump(1)
    await vi.waitFor(() => expect(server.load).toHaveBeenCalledTimes(2))
    await act(async () => respond({ path: 'CLAUDE.md', hash: 'h2' }))
    expect(badges()).toHaveLength(0)
    expect(editor().value).toBe('mine')
  })

  describe('conflict (409)', () => {
    function conflicted() {
      const server = fakeServer()
      server.save.mockImplementation(() => {
        server.set(listing(file('CLAUDE.md', 'session wrote this', 'h9'), file('.claude/notes.md', 'notes', 'n1')))
        return Promise.reject(
          new HttpError(409, 'file changed since it was read', {
            error: 'file changed since it was read',
            current_hash: 'h9',
          }),
        )
      })
      return server
    }

    async function editAndSave(server: ReturnType<typeof fakeServer>) {
      setup(server)
      await screen.findByRole('textbox')
      fireEvent.change(editor(), { target: { value: 'my version' } })
      fireEvent.click(screen.getByRole('button', { name: 'Save' }))
      return screen.findByRole('alert')
    }

    it('keeps my edits, shows the latest version and does not overwrite', async () => {
      const server = conflicted()
      const alert = await editAndSave(server)
      expect(alert.textContent).toMatch(/changed elsewhere/)
      expect(alert.textContent).toContain('session wrote this')
      expect(editor().value).toBe('my version')
      expect(server.save).toHaveBeenCalledTimes(1)
      expect(server.load).toHaveBeenCalledTimes(2)
    })

    it('loads the latest version when asked', async () => {
      const server = conflicted()
      await editAndSave(server)
      fireEvent.click(screen.getByRole('button', { name: /Load latest/ }))
      expect(editor().value).toBe('session wrote this')
      expect(screen.queryByRole('alert')).toBeNull()
      expect(server.save).toHaveBeenCalledTimes(1)
    })

    it('saves my version over the latest one only when asked', async () => {
      const server = conflicted()
      await editAndSave(server)
      server.save.mockImplementation(() => Promise.resolve({ path: 'CLAUDE.md', hash: 'h10' }))
      fireEvent.click(screen.getByRole('button', { name: 'Save mine anyway' }))
      await vi.waitFor(() =>
        expect(server.save).toHaveBeenLastCalledWith('p1', { path: 'CLAUDE.md', content: 'my version', base_hash: 'h9' }),
      )
      await vi.waitFor(() => expect(screen.queryByRole('alert')).toBeNull())
    })
  })

  it('shows other save errors', async () => {
    const server = fakeServer()
    server.save.mockImplementation(() => Promise.reject(new HttpError(400, 'content is larger than 1048576 bytes')))
    setup(server)
    await screen.findByRole('textbox')
    fireEvent.change(editor(), { target: { value: 'x' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
    expect((await screen.findByRole('alert')).textContent).toContain('content is larger than 1048576 bytes')
    expect(editor().value).toBe('x')
  })

  it('asks before dropping unsaved edits when switching files', async () => {
    const confirm = vi.fn(() => false)
    vi.stubGlobal('confirm', confirm)
    setup()
    await screen.findByRole('textbox')
    fireEvent.change(editor(), { target: { value: 'unsaved' } })
    fireEvent.click(fileButton('.claude/notes.md'))
    expect(confirm).toHaveBeenCalled()
    expect(editor().value).toBe('unsaved')
    vi.unstubAllGlobals()
  })
})
