import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useLang } from '../i18n/index.ts'
import { TopBar } from './TopBar.tsx'

afterEach(cleanup)
beforeEach(() => useLang.getState().setLang('en'))

describe('TopBar resume chip', () => {
  it('shows a chip that returns to the session being viewed', () => {
    const onResume = vi.fn()
    render(
      <TopBar
        sessions={[]}
        connection="open"
        view="dashboard"
        onViewChange={vi.fn()}
        resumeSession={{ name: 'pitwall · a49e31b6', onResume }}
      />,
    )
    fireEvent.click(screen.getByRole('button', { name: /Back to pitwall · a49e31b6/ }))
    expect(onResume).toHaveBeenCalledTimes(1)
  })

  it('has no chip without resumeSession', () => {
    render(<TopBar sessions={[]} connection="open" view="dashboard" onViewChange={vi.fn()} />)
    expect(screen.queryByRole('button', { name: /^Back to/ })).toBeNull()
  })
})
