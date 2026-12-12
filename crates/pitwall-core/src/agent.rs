//! 세션을 돌리는 에이전트 CLI (DESIGN.md 4.8). 없으면 Claude Code.

use std::str::FromStr;

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Agent {
    #[default]
    Claude,
    Codex,
}

impl Agent {
    pub fn as_str(self) -> &'static str {
        match self {
            Agent::Claude => "claude",
            Agent::Codex => "codex",
        }
    }

    /// serde가 기본값이면 쓰지 않게(`skip_serializing_if`). 옛 클라이언트·기록과 같은 모양을 지킨다.
    pub fn is_claude(&self) -> bool {
        *self == Agent::Claude
    }
}

impl FromStr for Agent {
    type Err = ();

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s {
            "claude" => Ok(Agent::Claude),
            "codex" => Ok(Agent::Codex),
            _ => Err(()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn agent_defaults_to_claude_and_round_trips() {
        assert_eq!(Agent::default(), Agent::Claude);
        assert_eq!(
            serde_json::from_str::<Agent>("\"codex\"").unwrap(),
            Agent::Codex
        );
        assert_eq!(serde_json::to_string(&Agent::Claude).unwrap(), "\"claude\"");
        assert_eq!("codex".parse::<Agent>(), Ok(Agent::Codex));
        assert!("gemini".parse::<Agent>().is_err());
        assert_eq!(Agent::Codex.as_str(), "codex");
    }
}
