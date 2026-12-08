//! 팀: 한 프로젝트 안에서 세션을 묶는 메모리 모델 (DESIGN.md 4.8).

mod book;
mod delivery;
mod limit;
mod log;

pub use book::{Team, TeamBook, TeamError, TeamId, validate_text};
pub use delivery::{Action, decide, render_input, typing_after};
pub use limit::{Limiter, Sender};
pub use log::{DeliveryState, MessageLog, TeamMessage};
