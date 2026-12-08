//! 팀: 한 프로젝트 안에서 세션을 묶는 메모리 모델 (DESIGN.md 4.8).

mod book;

pub use book::{Team, TeamBook, TeamError, TeamId, validate_text};
