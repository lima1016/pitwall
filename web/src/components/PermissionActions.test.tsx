import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useLang } from '../i18n/index.ts'
import { PermissionActions } from './PermissionActions.tsx'

afterEach(cleanup)
beforeEach(() => useLang.getState().setLang('en'))

describe('PermissionActions', () => {
  it('allows with one click', () => {
    const onAnswer = vi.fn()
    render(<PermissionActions busy={false} onAnswer={onAnswer} />)
    fireEvent.click(screen.getByRole('button', { name: 'Allow' }))
    expect(onAnswer).toHaveBeenCalledWith('allow', undefined)
  })

  it('asks for an optional reason before denying', () => {
    const onAnswer = vi.fn()
    render(<PermissionActions busy={false} onAnswer={onAnswer} />)
    fireEvent.click(screen.getByRole('button', { name: 'Deny' }))
    expect(onAnswer).not.toHaveBeenCalled()
    fireEvent.change(screen.getByLabelText('Reason for Claude (optional)'), {
      target: { value: '  use npm ci  ' },
    })
    fireEvent.click(screen.getByRole('button', { name: 'Send deny' }))
    expect(onAnswer).toHaveBeenCalledWith('deny', 'use npm ci')
  })

  it('denies without a reason when the field is empty', () => {
    const onAnswer = vi.fn()
    render(<PermissionActions busy={false} onAnswer={onAnswer} />)
    fireEvent.click(screen.getByRole('button', { name: 'Deny' }))
    fireEvent.submit(screen.getByLabelText('Reason for Claude (optional)'))
    expect(onAnswer).toHaveBeenCalledWith('deny', undefined)
  })

  it('cancels the deny form', () => {
    const onAnswer = vi.fn()
    render(<PermissionActions busy={false} onAnswer={onAnswer} />)
    fireEvent.click(screen.getByRole('button', { name: 'Deny' }))
    fireEvent.click(screen.getByRole('button', { name: 'Cancel' }))
    expect(screen.queryByLabelText('Reason for Claude (optional)')).toBeNull()
    expect(screen.getByRole('button', { name: 'Allow' })).toBeTruthy()
    expect(onAnswer).not.toHaveBeenCalled()
  })

  it('disables every button while an answer is being sent', () => {
    const onAnswer = vi.fn()
    render(<PermissionActions busy onAnswer={onAnswer} />)
    for (const b of screen.getAllByRole('button')) expect((b as HTMLButtonElement).disabled).toBe(true)
    fireEvent.click(screen.getByRole('button', { name: 'Allow' }))
    expect(onAnswer).not.toHaveBeenCalled()
    expect(screen.getByRole('status').textContent).toBe('Sending…')
  })

  it('renders in Korean', () => {
    useLang.getState().setLang('ko')
    render(<PermissionActions busy={false} onAnswer={vi.fn()} />)
    expect(screen.getByRole('button', { name: '허용' })).toBeTruthy()
    expect(screen.getByRole('button', { name: '거부' })).toBeTruthy()
  })
})
