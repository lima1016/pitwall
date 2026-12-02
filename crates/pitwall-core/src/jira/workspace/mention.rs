//! 댓글 조각 목록 → Jira wiki 표기 (spec 5.5, DESIGN.md 7.3).
//!
//! Cloud `[~accountid:<id>]`, Server/DC `[~<name>]`. id는 `[A-Za-z0-9:._@-]{1,128}`만 받아
//! 괄호·물결로 표기를 깨지 못하게 한다. 글 조각 안의 `[~`는 `\[~`로 바꿔 멘션으로 읽히지 않게 한다.

use serde::Deserialize;

/// 댓글 최대 글자 수(글 조각 + 멘션 이름).
pub const MAX_COMMENT_CHARS: usize = 8000;
/// 멘션 id 최대 길이.
pub const MAX_MENTION_ID: usize = 128;

/// 앱이 보내는 조각: `{ "text": "..." }` 또는 `{ "mention": { "id", "name" } }`.
#[derive(Clone, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Part {
    Text(String),
    Mention { id: String, name: String },
}

impl std::fmt::Debug for Part {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // 댓글 본문은 로그에 남기지 않는다.
        match self {
            Part::Text(t) => write!(f, "Text({} chars)", t.chars().count()),
            Part::Mention { .. } => f.write_str("Mention(..)"),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum PartError {
    #[error("the comment is empty")]
    Empty,
    #[error("the comment is too long")]
    TooLong,
    #[error("a mention id has characters that are not allowed")]
    BadMentionId,
}

/// 멘션 id 검사: `^[A-Za-z0-9:._@-]{1,128}$`.
pub fn is_mention_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= MAX_MENTION_ID
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b":._@-".contains(&b))
}

/// 조각 목록을 wiki 본문으로 만든다. 이어진 글 조각은 먼저 합친 뒤 `[~`를 막는다
/// (`"["` + `"~x]"`처럼 나눠 보내 멘션을 만들지 못하게).
pub fn build_comment(parts: &[Part], cloud: bool) -> Result<String, PartError> {
    let mut chars = 0usize;
    let mut has_content = false;
    let mut out = String::new();
    let mut pending = String::new();
    for p in parts {
        match p {
            Part::Text(t) => {
                chars += t.chars().count();
                has_content |= !t.trim().is_empty();
                pending.push_str(t);
            }
            Part::Mention { id, name } => {
                if !is_mention_id(id) {
                    return Err(PartError::BadMentionId);
                }
                chars += name.chars().count() + 1;
                has_content = true;
                out.push_str(&escape(&pending));
                pending.clear();
                if cloud {
                    out.push_str(&format!("[~accountid:{id}]"));
                } else {
                    out.push_str(&format!("[~{id}]"));
                }
            }
        }
        if chars > MAX_COMMENT_CHARS {
            return Err(PartError::TooLong);
        }
    }
    out.push_str(&escape(&pending));
    if !has_content {
        return Err(PartError::Empty);
    }
    Ok(out)
}

fn escape(text: &str) -> String {
    text.replace("[~", "\\[~")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn t(s: &str) -> Part {
        Part::Text(s.into())
    }

    fn m(id: &str) -> Part {
        Part::Mention {
            id: id.into(),
            name: "Kim".into(),
        }
    }

    #[test]
    fn mention_parts_build_safe_wiki() {
        let parts = [t("봐 주세요 "), m("557058:abc-1"), t(" 감사")];
        assert_eq!(
            build_comment(&parts, true).unwrap(),
            "봐 주세요 [~accountid:557058:abc-1] 감사"
        );
        assert_eq!(
            build_comment(&[m("kim.lee@corp"), t(" hi")], false).unwrap(),
            "[~kim.lee@corp] hi"
        );
        // 글 속 `[~`는 무력화, 나눠 보내도 마찬가지.
        assert_eq!(
            build_comment(&[t("가짜 [~accountid:x] 멘션")], true).unwrap(),
            "가짜 \\[~accountid:x] 멘션"
        );
        assert_eq!(
            build_comment(&[t("["), t("~boss]")], false).unwrap(),
            "\\[~boss]"
        );
        // 표기를 깨는 id는 거절.
        for bad in ["", "a]b", "a~b", "a[b", "a b", "가", &"a".repeat(129)] {
            assert_eq!(
                build_comment(&[m(bad)], true),
                Err(PartError::BadMentionId),
                "{bad}"
            );
        }
        assert!(build_comment(&[m(&"a".repeat(128))], true).is_ok());
    }

    #[test]
    fn empty_and_too_long() {
        assert_eq!(build_comment(&[], true), Err(PartError::Empty));
        assert_eq!(build_comment(&[t("  \n ")], true), Err(PartError::Empty));
        assert!(build_comment(&[t(&"가".repeat(8000))], true).is_ok());
        assert_eq!(
            build_comment(&[t(&"가".repeat(8001))], true),
            Err(PartError::TooLong)
        );
    }

    #[test]
    fn parts_deserialize_and_debug_hides_text() {
        let parts: Vec<Part> =
            serde_json::from_str(r#"[{"text":"비밀 내용"},{"mention":{"id":"kim","name":"Kim"}}]"#)
                .unwrap();
        assert_eq!(parts, vec![t("비밀 내용"), m("kim")]);
        assert!(!format!("{parts:?}").contains("비밀"));
        assert!(serde_json::from_str::<Vec<Part>>(r#"[{"other":1}]"#).is_err());
    }
}
