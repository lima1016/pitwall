//! 진행 창의 상태 (DESIGN.md M6.10 "진행 창"). 창을 그리는 쪽과 일하는 쪽이 이것만 주고받는다.
//! 플랫폼과 상관없어 테스트할 수 있다.

use std::time::Duration;

/// 단계 막대 하나의 상태. 막대는 상태만 보인다(차오르는 연출 없음).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LaneState {
    /// 아직: 빈 막대.
    Pending,
    /// 하는 중: 주황 전체.
    Run,
    /// 다른 프로그램 때문에 기다리는 중: 주황 깜빡임.
    Wait,
    /// 끝남: 진한 색 전체.
    Done,
    /// 실패: 빨강.
    Fail,
}

/// 상태 줄에 쓸 것. 글은 그리는 쪽이 언어에 맞게 고른다 ([`super::text`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Status {
    /// 다른 프로그램이 파일을 쓰는 중 · 기다리는 중.
    Waiting,
    /// vB로 업데이트했습니다.
    Updated {
        to: String,
    },
    /// 새 파일을 다른 프로그램이 쓰고 있었다 · vA로 되돌림.
    RolledBack {
        from: String,
    },
    /// 옛 버전으로 되돌리지 못했다 · 다시 시도.
    NotRestored,
    /// 설치 폴더를 다른 프로그램이 쓰고 있었다 · 바꾸지 않음.
    NotChanged,
    /// pitwall을 제거했습니다.
    Removed,
    StillRunning,
    DisconnectFailed,
    RegistrationFailed,
    ManifestFailed,
    /// 파일 N개 남음 · 창을 닫고 다시 시도.
    FilesLeft {
        count: u32,
    },
}

impl Status {
    /// 색: 기다림은 주황, 성공은 초록, 나머지는 빨강.
    pub fn tone(&self) -> Tone {
        match self {
            Status::Waiting => Tone::Warn,
            Status::Updated { .. } | Status::Removed => Tone::Ok,
            Status::RolledBack { .. }
            | Status::NotRestored
            | Status::NotChanged
            | Status::StillRunning
            | Status::DisconnectFailed
            | Status::RegistrationFailed
            | Status::ManifestFailed
            | Status::FilesLeft { .. } => Tone::Bad,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Tone {
    Warn,
    Ok,
    Bad,
}

/// 끝났을 때 아래 줄 오른쪽에 나오는 버튼.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    CopyLog,
    OpenLogs,
    Remove,
    Retry,
    Close,
}

/// 기본 선택은 닫기다. 명시적으로 이동해야 제거를 선택할 수 있다.
pub fn cycle(actions: &[Action], current: Option<Action>, back: bool) -> Option<Action> {
    let n = actions.len();
    let index = actions
        .iter()
        .position(|a| *a == current.unwrap_or(Action::Close))?;
    Some(
        actions[if back {
            (index + n - 1) % n
        } else {
            (index + 1) % n
        }],
    )
}

/// 실패했을 때 버튼(순서 그대로 왼쪽부터).
pub const FAIL_ACTIONS: [Action; 4] = [
    Action::CopyLog,
    Action::OpenLogs,
    Action::Retry,
    Action::Close,
];

/// 일하는 쪽이 창에 보내는 알림.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Event {
    /// 단계 상태와 오른쪽 작은 글(`3/61`, `27/27` 등).
    Lane {
        index: usize,
        state: LaneState,
        meta: String,
    },
    /// 진행률을 잴 수 있는 단계만: 지금까지 `done`/`total`.
    Count { index: usize, done: u32, total: u32 },
    /// 상태 줄. None이면 비운다.
    Status(Option<Status>),
    /// 끝: 버튼을 보이고 시계를 멈춘다. `close_after`가 있으면 그 뒤 창이 닫힌다.
    Finish {
        actions: Vec<Action>,
        close_after: Option<Duration>,
    },
    /// [다시 시도]: 처음 상태로.
    Reset,
}

/// 일하는 쪽이 알림을 보내는 곳.
pub trait Report: Send + Sync {
    fn send(&self, event: Event);
    /// 이번 실행의 기록 줄([기록 복사]용).
    fn log(&self, _line: &str) {}
}

#[derive(Debug, Clone, PartialEq)]
pub struct Lane {
    pub state: LaneState,
    pub meta: String,
    /// 진행률을 잴 수 있는 단계만 0~1. 나머지는 None(상태로만 그린다).
    pub fill: Option<f32>,
}

/// 창 하나의 상태.
#[derive(Debug, Clone, PartialEq)]
pub struct Board {
    pub lanes: Vec<Lane>,
    pub status: Option<Status>,
    pub actions: Vec<Action>,
    pub finished: bool,
    /// 끝났을 때 멈춘 시간. 진행 중에는 None(시계가 흐른다).
    pub stopped_at: Option<Duration>,
}

impl Board {
    pub fn new(lanes: usize) -> Self {
        Board {
            lanes: (0..lanes)
                .map(|_| Lane {
                    state: LaneState::Pending,
                    meta: String::new(),
                    fill: None,
                })
                .collect(),
            status: None,
            actions: Vec::new(),
            finished: false,
            stopped_at: None,
        }
    }

    /// 알림 하나를 반영한다. `elapsed`는 시작부터 지금까지(끝날 때 시계를 멈추는 데 쓴다).
    pub fn apply(&mut self, event: &Event, elapsed: Duration) {
        match event {
            Event::Lane { index, state, meta } => {
                if let Some(l) = self.lanes.get_mut(*index) {
                    l.state = *state;
                    l.meta.clone_from(meta);
                    if *state != LaneState::Run && l.fill.is_some() && *state != LaneState::Wait {
                        // 끝나거나 실패하면 막대 전체를 그 색으로 그린다.
                        l.fill = None;
                    }
                }
            }
            Event::Count { index, done, total } => {
                if let Some(l) = self.lanes.get_mut(*index) {
                    l.state = LaneState::Run;
                    l.meta = format!("{done}/{total}");
                    l.fill = Some(if *total == 0 {
                        1.0
                    } else {
                        (*done as f32 / *total as f32).clamp(0.0, 1.0)
                    });
                }
            }
            Event::Status(s) => self.status.clone_from(s),
            Event::Finish { actions, .. } => {
                self.actions.clone_from(actions);
                self.finished = true;
                self.stopped_at = Some(elapsed);
            }
            Event::Reset => *self = Board::new(self.lanes.len()),
        }
    }

    /// 실제 완료한 단계와 측정된 파일 수만큼 이동하고 성공 통지를 받은 뒤 결승선을 지난다.
    pub fn distance(&self) -> f32 {
        if self.status.as_ref().is_some_and(|s| s.tone() == Tone::Ok) {
            return 1.0;
        }
        let done: f32 = self
            .lanes
            .iter()
            .map(|l| match l.state {
                LaneState::Done => 1.0,
                LaneState::Run => l.fill.unwrap_or(0.0),
                _ => 0.0,
            })
            .sum();
        0.78 * done / self.lanes.len().max(1) as f32
    }

    /// 아래 줄 왼쪽에 쓰는 단계 번호(1부터). 하는 중·기다리는 중·실패인 단계가 있으면 그 번호,
    /// 없으면 끝난 단계 수.
    pub fn step(&self) -> usize {
        self.lanes
            .iter()
            .rposition(|l| matches!(l.state, LaneState::Run | LaneState::Wait | LaneState::Fail))
            .map(|i| i + 1)
            .unwrap_or_else(|| {
                self.lanes
                    .iter()
                    .filter(|l| l.state == LaneState::Done)
                    .count()
            })
    }

    /// 아래 줄 왼쪽: `2/4 · 0:03`. 끝났으면 멈춘 시간을 쓴다.
    pub fn footer(&self, elapsed: Duration) -> String {
        let t = self.stopped_at.unwrap_or(elapsed).as_secs();
        format!(
            "{}/{} · {}:{:02}",
            self.step(),
            self.lanes.len(),
            t / 60,
            t % 60
        )
    }

    /// 창 [X]를 받아들이는지. 작업 중에는 닫지 않는다.
    pub fn can_close(&self) -> bool {
        self.finished
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keyboard_starts_with_cancel_and_cycles_available_actions() {
        let choices = [Action::Close, Action::Remove];
        assert_eq!(cycle(&choices, None, false), Some(Action::Remove));
        assert_eq!(
            cycle(&choices, Some(Action::Remove), false),
            Some(Action::Close)
        );
        assert_eq!(
            cycle(&FAIL_ACTIONS, Some(Action::Close), true),
            Some(Action::Retry)
        );
        assert_eq!(cycle(&[], None, true), None);
    }

    #[test]
    fn only_success_crosses_the_line() {
        let mut b = Board::new(4);
        b.apply(
            &Event::Count {
                index: 3,
                done: 8,
                total: 8,
            },
            Duration::ZERO,
        );
        assert!(b.distance() < 1.0);
        b.status = Some(Status::NotRestored);
        assert!(b.distance() < 1.0);
        b.status = Some(Status::Removed);
        assert_eq!(b.distance(), 1.0);
        b.apply(&Event::Reset, Duration::ZERO);
        assert_eq!(b.distance(), 0.0);
    }

    fn lane(index: usize, state: LaneState, meta: &str) -> Event {
        Event::Lane {
            index,
            state,
            meta: meta.to_owned(),
        }
    }

    const T: Duration = Duration::from_secs(3);

    #[test]
    fn starts_empty_and_follows_lanes() {
        let mut b = Board::new(4);
        assert_eq!(b.footer(Duration::ZERO), "0/4 · 0:00");
        b.apply(&lane(0, LaneState::Run, ""), T);
        assert_eq!(b.footer(T), "1/4 · 0:03");
        b.apply(&lane(0, LaneState::Done, ""), T);
        b.apply(&lane(1, LaneState::Wait, "3/61"), T);
        assert_eq!(b.lanes[1].state, LaneState::Wait);
        assert_eq!(b.lanes[1].meta, "3/61");
        assert_eq!(b.footer(Duration::from_secs(75)), "2/4 · 1:15");
        assert!(!b.can_close(), "작업 중에는 닫지 않는다");
    }

    #[test]
    fn count_fills_only_measurable_lane() {
        let mut b = Board::new(4);
        b.apply(
            &Event::Count {
                index: 3,
                done: 12,
                total: 27,
            },
            T,
        );
        assert_eq!(b.lanes[3].state, LaneState::Run);
        assert_eq!(b.lanes[3].meta, "12/27");
        assert!((b.lanes[3].fill.unwrap() - 12.0 / 27.0).abs() < 1e-6);
        assert_eq!(b.lanes[0].fill, None, "다른 단계는 상태로만 그린다");
        b.apply(&lane(3, LaneState::Fail, "24/27"), T);
        assert_eq!(b.lanes[3].fill, None, "실패하면 막대 전체를 빨강으로");
        b.apply(
            &Event::Count {
                index: 2,
                done: 0,
                total: 0,
            },
            T,
        );
        assert_eq!(b.lanes[2].fill, Some(1.0));
    }

    #[test]
    fn finish_shows_buttons_and_stops_clock() {
        let mut b = Board::new(4);
        b.apply(&lane(2, LaneState::Fail, "30초"), T);
        b.apply(
            &Event::Status(Some(Status::RolledBack {
                from: "0.3.2".into(),
            })),
            T,
        );
        b.apply(
            &Event::Finish {
                actions: FAIL_ACTIONS.to_vec(),
                close_after: None,
            },
            Duration::from_secs(31),
        );
        assert!(b.can_close());
        assert_eq!(b.actions, FAIL_ACTIONS.to_vec());
        assert_eq!(
            b.footer(Duration::from_secs(99)),
            "3/4 · 0:31",
            "끝나면 시계가 멈춘다"
        );
        assert_eq!(b.status.as_ref().unwrap().tone(), Tone::Bad);
    }

    #[test]
    fn reset_goes_back_to_start() {
        let mut b = Board::new(4);
        b.apply(&lane(0, LaneState::Done, ""), T);
        b.apply(&Event::Status(Some(Status::Waiting)), T);
        b.apply(
            &Event::Finish {
                actions: vec![Action::Close],
                close_after: None,
            },
            T,
        );
        b.apply(&Event::Reset, T);
        assert_eq!(b, Board::new(4));
    }

    #[test]
    fn tones() {
        assert_eq!(Status::Waiting.tone(), Tone::Warn);
        assert_eq!(Status::Updated { to: "0.3.3".into() }.tone(), Tone::Ok);
        assert_eq!(Status::Removed.tone(), Tone::Ok);
        assert_eq!(Status::NotChanged.tone(), Tone::Bad);
        assert_eq!(Status::FilesLeft { count: 3 }.tone(), Tone::Bad);
    }
}
