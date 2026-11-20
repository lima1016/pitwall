/**
 * 외부 차트 라이브러리 없이 SVG로 직접 그리는 막대 차트 (DESIGN.md 8장).
 * 폭은 viewBox 0..100(퍼센트)으로 그리고 SVG가 칸 너비에 맞춰 늘어난다.
 * 그려질 때의 짧은 애니메이션은 CSS(`.bar-grow`)가 맡는다. 값은 항상 텍스트로도 보여 준다 (색만으로 구분하지 않는다).
 */

export interface Segment {
  key: string
  label: string
  value: number
  color: string
}

/** NaN, 음수, 무한대는 0으로 본다 */
const safe = (n: number) => (Number.isFinite(n) && n > 0 ? n : 0)

/** 가로 스택 막대 하나. 합이 0이면 빈 트랙만 그린다 */
export function StackedBar({ segments, ariaLabel, height = 8 }: { segments: Segment[]; ariaLabel: string; height?: number }) {
  const total = segments.reduce((sum, s) => sum + safe(s.value), 0)
  // 칸마다 왼쪽 시작 위치(앞 칸들의 폭 합)를 미리 계산한다. 값이 0인 칸은 그리지 않는다.
  const drawn = segments
    .filter((s) => safe(s.value) > 0)
    .reduce<{ s: Segment; x: number; width: number }[]>((acc, s) => {
      const last = acc.at(-1)
      const x = last ? last.x + last.width : 0
      return [...acc, { s, x, width: (safe(s.value) / total) * 100 }]
    }, [])
  return (
    <svg
      className="stackbar"
      role="img"
      aria-label={ariaLabel}
      width="100%"
      height={height}
      viewBox={`0 0 100 ${height}`}
      preserveAspectRatio="none"
    >
      <g className="bar-grow">
        {drawn.map(({ s, x, width }) => (
          <rect key={s.key} data-key={s.key} x={x} y={0} width={width} height={height} fill={s.color}>
            <title>{`${s.label}: ${safe(s.value)}`}</title>
          </rect>
        ))}
      </g>
    </svg>
  )
}

export interface BarRow {
  key: string
  label: string
  value: number
  /** 막대 옆에 쓰는 값 (예: `$12.50`) */
  valueLabel: string
}

/** 막대 한 줄의 높이와 위아래 여백(viewBox 단위 = px). 막대 사이 간격은 이 여백과 CSS 행 간격이 만든다 */
const BAR_HEIGHT = 28
const BAR_INSET = 7

/** 가로 막대 그래프: 이름 + 막대(배경 격자선) + 막대 끝의 값. 가장 큰 값이 가장 긴 막대다. 순서는 호출하는 쪽이 정한다 */
export function BarList({ rows, ariaLabel }: { rows: BarRow[]; ariaLabel: string }) {
  if (rows.length === 0) return null
  const max = Math.max(...rows.map((r) => safe(r.value)))
  return (
    <ul className="barlist" aria-label={ariaLabel}>
      {rows.map((r) => {
        const width = max > 0 ? (safe(r.value) / max) * 100 : 0
        return (
          <li key={r.key}>
            <span className="bar-label" title={r.label}>
              {r.label}
            </span>
            <div className="bar-plot">
              <svg
                className="bar-track"
                role="img"
                aria-label={`${r.label}: ${r.valueLabel}`}
                width="100%"
                height={BAR_HEIGHT}
                viewBox={`0 0 100 ${BAR_HEIGHT}`}
                preserveAspectRatio="none"
              >
                {/* 배경 격자선: 25% 간격 세로선. 선 굵기는 늘어나지 않게 non-scaling-stroke */}
                {[0, 25, 50, 75, 100].map((x) => (
                  <line
                    key={x}
                    className="bar-gridline"
                    x1={x}
                    x2={x}
                    y1={0}
                    y2={BAR_HEIGHT}
                    vectorEffect="non-scaling-stroke"
                  />
                ))}
                <rect
                  className="bar-grow"
                  data-bar={r.key}
                  x={0}
                  y={BAR_INSET}
                  width={width}
                  height={BAR_HEIGHT - BAR_INSET * 2}
                  fill="var(--accent)"
                />
              </svg>
              {/* 값은 막대 끝에 붙인다 */}
              <span className="bar-value" style={{ left: `${width}%` }}>
                {r.valueLabel}
              </span>
            </div>
          </li>
        )
      })}
    </ul>
  )
}
