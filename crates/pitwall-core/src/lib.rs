//! pitwall 도메인 로직. axum이나 HTTP 타입에 의존하지 않는다.

pub mod accounts;
pub mod agent;
pub mod atomic_file;
pub mod claude_update;
pub(crate) mod conpty;
pub mod diff;
pub mod discover;
pub mod events;
pub mod files;
pub mod git;
pub mod gitlab;
pub mod hooks;
pub mod jira;
#[cfg(windows)]
pub mod job_ledger;
#[cfg(windows)]
mod job_tree;
pub mod launch;
pub mod maintenance;
pub mod memory;
pub mod names;
pub mod paths;
pub mod permission;
pub mod pr;
pub mod process;
pub mod project;
pub mod pty;
pub mod restore;
pub mod session;
pub mod ship;
pub mod team;
pub mod term_modes;
pub mod term_screen;
pub mod worktree_include;

/// pitwall 버전 (Cargo 패키지 버전).
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_is_not_empty() {
        assert!(!VERSION.is_empty());
    }
}
