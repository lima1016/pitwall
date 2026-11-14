/** 비용: 소수점 2자리 USD, 천단위 구분 (예: $1,234.50) */
export function formatUsd(value: number): string {
  return `$${value.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`
}

/** 토큰 수: 천단위 구분 (예: 1,234,567) */
export function formatTokens(value: number): string {
  return value.toLocaleString('en-US')
}
