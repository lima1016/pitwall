//! `jira_seen.json`: 사이트마다 마지막 확인 시각과 이미 알린 키 (DESIGN.md 5장, M6.5-J1).

use std::collections::{HashMap, VecDeque};
use std::io;
use std::path::PathBuf;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::Notice;
use crate::paths;

/// 사이트마다 기억하는 키 수.
pub const MAX_KEYS: usize = 500;

pub fn seen_path() -> PathBuf {
    paths::pitwall_home().join("jira_seen.json")
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct SiteSeen {
    pub last_checked: Option<Timestamp>,
    #[serde(default)]
    pub keys: VecDeque<String>,
}

impl SiteSeen {
    /// 처음 보는 것만 돌려주고 기억한다(최근 [`MAX_KEYS`]개).
    pub fn filter_new(&mut self, notices: Vec<Notice>) -> Vec<Notice> {
        let mut out = Vec::new();
        for n in notices {
            if self.keys.contains(&n.key) {
                continue;
            }
            self.keys.push_back(n.key.clone());
            while self.keys.len() > MAX_KEYS {
                self.keys.pop_front();
            }
            out.push(n);
        }
        out
    }

    /// 다음 확인이 물을 분: 지난 확인 이후(올림) + 2분 겹침. 처음이면 None(기준만 적는다).
    pub fn since_minutes(&self, now: Timestamp) -> Option<u32> {
        let last = self.last_checked?;
        // 올림 + 겹침 2분: 확인 자체가 수십 초 걸려도 창 경계의 일이 빠지지 않게. 중복은 키가 거른다.
        let secs = (now - last).as_secs().max(0);
        let mins = (secs + 59) / 60 + 2;
        Some(mins.clamp(2, 1440) as u32)
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct SeenFile {
    #[serde(default)]
    pub sites: HashMap<Uuid, SiteSeen>,
}

#[derive(Debug, Clone)]
pub struct SeenStore {
    path: PathBuf,
}

impl SeenStore {
    pub fn new(path: PathBuf) -> Self {
        SeenStore { path }
    }

    /// 없거나 깨졌으면 빈 기록(→ 다음 확인은 기준만 적는다).
    pub fn load(&self) -> SeenFile {
        std::fs::read_to_string(&self.path)
            .ok()
            .and_then(|t| serde_json::from_str(&t).ok())
            .unwrap_or_default()
    }

    /// 임시 파일에 쓰고 바꿔 끼운다. 사이트가 없으면 파일을 지운다(Jira 계정이 없으면 파일도 없다).
    pub fn save(&self, file: &SeenFile) -> io::Result<()> {
        if file.sites.is_empty() {
            return match std::fs::remove_file(&self.path) {
                Err(e) if e.kind() != io::ErrorKind::NotFound => Err(e),
                _ => Ok(()),
            };
        }
        let text = serde_json::to_string(file).map_err(io::Error::other)?;
        crate::atomic_file::write_atomic(&self.path, text.as_bytes())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jira::NoticeKind;

    fn notice(key: &str) -> Notice {
        Notice {
            site_id: Uuid::nil(),
            site: None,
            kind: NoticeKind::Assigned,
            issue_key: "PW-1".into(),
            summary: String::new(),
            actor: String::new(),
            excerpt: None,
            url: String::new(),
            key: key.into(),
            at: None,
            status: None,
        }
    }

    #[test]
    fn overlap_does_not_repeat() {
        let mut s = SiteSeen::default();
        assert_eq!(s.filter_new(vec![notice("a"), notice("b")]).len(), 2);
        assert_eq!(s.filter_new(vec![notice("a"), notice("b")]).len(), 0);
        assert_eq!(s.filter_new(vec![notice("b"), notice("c")]).len(), 1);
    }

    #[test]
    fn seen_keeps_500() {
        let mut s = SiteSeen::default();
        s.filter_new((0..600).map(|i| notice(&i.to_string())).collect());
        assert_eq!(s.keys.len(), MAX_KEYS);
        assert_eq!(s.keys.front().unwrap(), "100");
    }

    #[test]
    fn since_minutes_overlaps_and_clamps() {
        let now = Timestamp::now();
        let mut s = SiteSeen::default();
        assert_eq!(s.since_minutes(now), None);
        s.last_checked = Some(now - jiff::SignedDuration::from_mins(5));
        assert_eq!(s.since_minutes(now), Some(7));
        s.last_checked = Some(now - jiff::SignedDuration::from_secs(301));
        assert_eq!(s.since_minutes(now), Some(8));
        s.last_checked = Some(now);
        assert_eq!(s.since_minutes(now), Some(2));
        s.last_checked = Some(now - jiff::SignedDuration::from_hours(24 * 9));
        assert_eq!(s.since_minutes(now), Some(1440));
    }

    #[test]
    fn broken_seen_file_starts_empty_and_roundtrips() {
        let dir = tempfile::tempdir().unwrap();
        let store = SeenStore::new(dir.path().join("jira_seen.json"));
        assert_eq!(store.load(), SeenFile::default());
        std::fs::write(dir.path().join("jira_seen.json"), "{").unwrap();
        assert_eq!(store.load(), SeenFile::default());
        let mut f = SeenFile::default();
        f.sites.insert(
            Uuid::nil(),
            SiteSeen {
                last_checked: Some(Timestamp::now()),
                keys: ["k".to_owned()].into(),
            },
        );
        store.save(&f).unwrap();
        assert_eq!(store.load(), f);
    }

    /// 바꿔 끼우지 못해도 임시 파일이 남지 않는다.
    #[test]
    fn failed_save_leaves_no_temp_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("jira_seen.json");
        // 대상 자리에 폴더가 있으면 이름 바꾸기가 실패한다.
        std::fs::create_dir(&path).unwrap();
        let mut f = SeenFile::default();
        f.sites.insert(Uuid::nil(), SiteSeen::default());
        assert!(SeenStore::new(path).save(&f).is_err());
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
    }

    /// 사이트가 하나도 없으면 파일을 지운다(없으면 그대로 성공).
    #[test]
    fn empty_save_removes_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("jira_seen.json");
        let store = SeenStore::new(path.clone());
        let mut f = SeenFile::default();
        f.sites.insert(Uuid::nil(), SiteSeen::default());
        store.save(&f).unwrap();
        assert!(path.exists());
        store.save(&SeenFile::default()).unwrap();
        assert!(!path.exists());
        store.save(&SeenFile::default()).unwrap();
    }
}
