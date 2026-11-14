import { useEffect, useState } from 'react'

/** 탭 제목 배지 (DESIGN.md 8장): `(2) pitwall`. 0이면 원래 제목 */
export function badgeTitle(base: string, waiting: number): string {
  return waiting > 0 ? `(${waiting}) ${base}` : base
}

/** 대기 중인 세션 수를 탭 제목 앞에 붙인다. 원래 제목은 처음 마운트할 때 읽고, 언마운트하면 되돌린다. */
export function useTitleBadge(waiting: number): void {
  const [base] = useState(() => document.title)
  useEffect(() => {
    document.title = badgeTitle(base, waiting)
  }, [base, waiting])
  useEffect(
    () => () => {
      document.title = base
    },
    [base],
  )
}
