//! 세션끼리 주고받는 메시지의 반복 방지 (DESIGN.md 4.9).

use std::collections::{BTreeMap, VecDeque};
use std::time::{Duration, Instant};

use uuid::Uuid;

use super::TeamId;

/// 사용자 메시지 없이 세션끼리 보낸 메시지가 이 개수를 넘으면 멈춘다.
pub const MAX_CHAIN: u32 = 20;
/// 60초 창 안에서 이 개수를 넘으면 멈춘다.
pub const MAX_BURST: usize = 30;
pub const BURST_WINDOW: Duration = Duration::from_secs(60);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Sender {
    User,
    Session(Uuid),
}

#[derive(Debug, Default)]
pub struct Limiter {
    chain: BTreeMap<TeamId, u32>,
    window: BTreeMap<TeamId, VecDeque<Instant>>,
}

impl Limiter {
    pub fn new() -> Self {
        Self::default()
    }

    /// 메시지 하나(받는 수와 무관)를 센다. true면 이번에 멈춰야 한다.
    pub fn record(&mut self, team: &str, from: &Sender, now: Instant) -> bool {
        let Sender::Session(_) = from else {
            self.chain.remove(team);
            return false;
        };
        let chain = self.chain.entry(team.to_string()).or_insert(0);
        *chain += 1;
        let over_chain = *chain > MAX_CHAIN;
        let w = self.window.entry(team.to_string()).or_default();
        while w
            .front()
            .is_some_and(|&t| now.saturating_duration_since(t) >= BURST_WINDOW)
        {
            w.pop_front();
        }
        w.push_back(now);
        over_chain || w.len() > MAX_BURST
    }

    /// 이어가기: 연쇄 수와 60초 창을 모두 비운다.
    pub fn reset(&mut self, team: &str) {
        self.chain.remove(team);
        self.window.remove(team);
    }

    /// 지금 연쇄 수(시험용).
    #[cfg(test)]
    pub fn chain(&self, team: &str) -> u32 {
        self.chain.get(team).copied().unwrap_or(0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s() -> Sender {
        Sender::Session(Uuid::nil())
    }

    #[test]
    fn limiter_pauses_on_21st_and_user_resets() {
        let mut l = Limiter::new();
        let t0 = Instant::now();
        // 창에 걸리지 않게 3초 간격
        let at = |i: u64| t0 + Duration::from_secs(i * 3);
        for i in 0..20 {
            assert!(!l.record("t", &s(), at(i)), "{i}");
        }
        assert!(l.record("t", &s(), at(20)));
        assert!(!l.record("t", &Sender::User, at(21)));
        for i in 22..42 {
            assert!(!l.record("t", &s(), at(i)), "{i}");
        }
        assert!(l.record("t", &s(), at(42)));
    }

    #[test]
    fn limiter_burst_31_in_60s() {
        let mut l = Limiter::new();
        let t0 = Instant::now();
        for i in 0..30u64 {
            assert!(!l.record("t", &s(), t0 + Duration::from_millis(i)), "{i}");
            if i % 15 == 14 {
                l.record("t", &Sender::User, t0); // 사용자는 연쇄 수만 0으로
            }
        }
        assert!(l.record("t", &s(), t0 + Duration::from_secs(59)));
        // 61초 뒤엔 다시 센다
        assert!(!l.record("t", &s(), t0 + Duration::from_secs(61 + 1)));
    }

    #[test]
    fn user_messages_do_not_count_in_window() {
        let mut l = Limiter::new();
        let t0 = Instant::now();
        for _ in 0..100 {
            assert!(!l.record("t", &Sender::User, t0));
        }
        assert!(!l.record("t", &s(), t0));
    }

    #[test]
    fn teams_are_independent() {
        let mut l = Limiter::new();
        let t0 = Instant::now();
        for i in 0..20u64 {
            l.record("a", &s(), t0 + Duration::from_secs(i * 3));
        }
        assert!(!l.record("b", &s(), t0));
    }
}
