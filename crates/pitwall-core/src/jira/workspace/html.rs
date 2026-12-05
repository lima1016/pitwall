//! Jira가 그린 HTML(설명·댓글) → 일반 글자 (spec 5.7 "본문 변환").
//!
//! 블록 태그는 줄바꿈, 목록 항목 앞에 `• `(항목 사이 빈 줄 없음), 제목(`h1`~`h6`) 앞에 `## `,
//! 링크는 글자만, 이미지는 `[이미지]`, 스크립트·스타일 내용은 버리고, 엔티티를 풀고,
//! 연속 빈 줄은 하나로. 그 밖의 서식은 남기지 않는다.

/// 줄을 바꾸는 태그.
const BLOCK: &[&str] = &[
    "p",
    "br",
    "li",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "pre",
    "tr",
    "div",
    "blockquote",
    "ul",
    "ol",
    "table",
];

/// `html`을 일반 글자로 바꾼다. `max_chars`자를 넘으면 자르고 `…`를 붙인다.
pub fn html_to_text(html: &str, max_chars: usize) -> String {
    let mut out = String::with_capacity(html.len().min(max_chars * 2));
    let mut rest = html;
    let mut in_pre = 0usize;
    // 다음 글자 앞에 붙일 줄머리 (`• `, `## `).
    let mut lead: Option<&str> = None;
    while !rest.is_empty() {
        let Some(lt) = rest.find('<') else {
            push_text(&mut out, rest, in_pre > 0, &mut lead);
            break;
        };
        push_text(&mut out, &rest[..lt], in_pre > 0, &mut lead);
        rest = &rest[lt..];
        // 주석
        if let Some(after) = rest.strip_prefix("<!--") {
            rest = after.find("-->").map_or("", |i| &after[i + 3..]);
            continue;
        }
        let Some(gt) = tag_end(rest) else {
            // 닫히지 않은 `<`는 글자로 둔다.
            push_text(&mut out, rest, in_pre > 0, &mut lead);
            break;
        };
        let tag = &rest[1..gt];
        rest = &rest[gt + 1..];
        let closing = tag.starts_with('/');
        let name: String = tag
            .trim_start_matches('/')
            .chars()
            .take_while(|c| c.is_ascii_alphanumeric())
            .collect::<String>()
            .to_ascii_lowercase();
        if !closing && (name == "script" || name == "style") {
            // 내용째 버린다. 닫는 태그가 없으면 끝까지 버린다.
            let lower = rest.to_ascii_lowercase();
            let close = format!("</{name}");
            rest = match lower.find(&close) {
                Some(i) => {
                    let after = &rest[i..];
                    after.find('>').map_or("", |j| &after[j + 1..])
                }
                None => "",
            };
            continue;
        }
        if name == "pre" {
            if closing {
                in_pre = in_pre.saturating_sub(1);
            } else {
                in_pre += 1;
            }
        }
        if name == "img" {
            out.push_str(lead.take().unwrap_or(""));
            out.push_str("[이미지]");
            continue;
        }
        let heading = matches!(name.as_str(), "h1" | "h2" | "h3" | "h4" | "h5" | "h6");
        if closing && (name == "li" || heading) {
            lead = None;
        }
        // `</li>` 뒤는 다음 항목이나 목록 끝이 줄을 바꾼다.
        if BLOCK.contains(&name.as_str()) && !(closing && name == "li") {
            out.push('\n');
            if !closing && name == "li" {
                lead = Some("• ");
            } else if !closing && heading {
                lead = Some("## ");
            }
        }
        if out.chars().count() > max_chars + 64 {
            break;
        }
    }
    let text = tidy(&out);
    truncate(&text, max_chars)
}

/// `<`에서 시작하는 태그의 `>` 위치. 따옴표 안의 `>`는 건너뛴다.
fn tag_end(s: &str) -> Option<usize> {
    let mut quote: Option<char> = None;
    for (i, c) in s.char_indices().skip(1) {
        match (quote, c) {
            (Some(q), c) if c == q => quote = None,
            (Some(_), _) => {}
            (None, '"' | '\'') => quote = Some(c),
            (None, '>') => return Some(i),
            (None, '<') => return None,
            _ => {}
        }
    }
    None
}

fn push_text(out: &mut String, raw: &str, pre: bool, lead: &mut Option<&str>) {
    let mut decoded = decode_entities(raw);
    if lead.is_some() && decoded.chars().any(|c| !c.is_whitespace()) {
        out.push_str(lead.take().unwrap_or(""));
        decoded = decoded.trim_start().to_owned();
    }
    if pre {
        out.push_str(&decoded);
        return;
    }
    // HTML 공백(줄바꿈 포함)은 공백 하나로.
    let mut last_space = out.ends_with(' ') || out.ends_with('\n') || out.is_empty();
    for c in decoded.chars() {
        if c.is_whitespace() && c != '\u{a0}' {
            if !last_space {
                out.push(' ');
                last_space = true;
            }
        } else {
            out.push(if c == '\u{a0}' { ' ' } else { c });
            last_space = false;
        }
    }
}

/// HTML 엔티티를 푼다. 모르는 이름은 그대로 둔다.
pub fn decode_entities(s: &str) -> String {
    if !s.contains('&') {
        return s.to_owned();
    }
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        rest = &rest[amp..];
        let end = rest
            .char_indices()
            .take(12)
            .find(|(_, c)| *c == ';')
            .map(|(i, _)| i);
        let Some(end) = end else {
            out.push('&');
            rest = &rest[1..];
            continue;
        };
        let ent = &rest[1..end];
        let ch = match ent {
            "amp" => Some('&'),
            "lt" => Some('<'),
            "gt" => Some('>'),
            "quot" => Some('"'),
            "apos" => Some('\''),
            "nbsp" => Some('\u{a0}'),
            "hellip" => Some('…'),
            "mdash" => Some('—'),
            "ndash" => Some('–'),
            "lsquo" => Some('‘'),
            "rsquo" => Some('’'),
            "ldquo" => Some('“'),
            "rdquo" => Some('”'),
            _ => ent
                .strip_prefix("#x")
                .or_else(|| ent.strip_prefix("#X"))
                .and_then(|h| u32::from_str_radix(h, 16).ok())
                .or_else(|| ent.strip_prefix('#').and_then(|d| d.parse().ok()))
                .and_then(char::from_u32),
        };
        match ch {
            Some(c) => {
                out.push(c);
                rest = &rest[end + 1..];
            }
            None => {
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

/// 줄 끝 공백을 지우고, 연속 빈 줄을 하나로, 앞뒤 빈 줄을 지운다. 목록 항목끼리는 빈 줄 없이 붙인다.
fn tidy(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut blank = 0;
    let mut prev_item = false;
    for line in s.lines() {
        let line = line.trim_end();
        if line.trim().is_empty() {
            blank += 1;
            continue;
        }
        let item = line.starts_with("• ");
        if !out.is_empty() {
            out.push('\n');
            if blank > 0 && !(item && prev_item) {
                out.push('\n');
            }
        }
        blank = 0;
        prev_item = item;
        out.push_str(line);
    }
    out
}

fn truncate(s: &str, max_chars: usize) -> String {
    if s.chars().count() <= max_chars {
        return s.to_owned();
    }
    let mut t: String = s.chars().take(max_chars).collect();
    t.push('…');
    t
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rendered_html_to_text() {
        let html = "<p>첫 줄 &amp; <b>굵게</b><br/>둘째 줄</p>\n\n\n<p>링크: <a href=\"https://x?a=1&gt;\">여기</a></p>\
            <script>alert('x')</script><style>p{color:red}</style>\
            <ul><li>하나</li><li>둘</li></ul><h2>제목</h2><p>&lt;tag&gt; &#65;&#x42; &nbsp;끝</p>\
            <p><img src=\"a.png\" alt=\"a > b\"/></p>";
        let text = html_to_text(html, 4000);
        assert_eq!(
            text,
            "첫 줄 & 굵게\n둘째 줄\n\n링크: 여기\n\n• 하나\n• 둘\n\n## 제목\n\n<tag> AB  끝\n\n[이미지]"
        );
        assert!(!text.contains("alert") && !text.contains("color"));
    }

    #[test]
    fn pre_keeps_newlines_and_unclosed_script_drops_rest() {
        assert_eq!(
            html_to_text("<pre>a\n  b</pre><p>c</p>", 100),
            "a\n  b\n\nc"
        );
        assert_eq!(html_to_text("앞<SCRIPT>bad()", 100), "앞");
        assert_eq!(html_to_text("a < b", 100), "a < b");
        assert_eq!(html_to_text("<!-- x -->y", 100), "y");
    }

    #[test]
    fn list_items_stay_together_and_headings_are_marked() {
        assert_eq!(
            html_to_text(
                "<h3>할 일</h3><ul><li><p>가</p></li><li>나<ul><li>다</li></ul></li></ul><p>끝</p>",
                100
            ),
            "## 할 일

• 가
• 나
• 다

끝"
        );
    }

    #[test]
    fn limit_adds_ellipsis() {
        let t = html_to_text(&format!("<p>{}</p>", "가".repeat(50)), 10);
        assert_eq!(t, format!("{}…", "가".repeat(10)));
        assert_eq!(html_to_text("", 10), "");
    }

    #[test]
    fn unknown_entities_stay() {
        assert_eq!(decode_entities("a &foo; b & c"), "a &foo; b & c");
        assert_eq!(decode_entities("&#xZZ;"), "&#xZZ;");
    }
}
