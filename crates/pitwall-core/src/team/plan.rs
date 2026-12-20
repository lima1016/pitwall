//! 팀 작업 장부: 리더의 계획을 검사하고 작업 상태·의존을 옮긴다 (DESIGN.md 4.9). I/O 없음.

use serde::{Deserialize, Serialize};

use super::MemberSpec;

pub const MAX_TASKS: usize = 20;
pub const MAX_NEW_MEMBERS: usize = 6;
pub const TITLE_MAX_CHARS: usize = 80;
pub const SPEC_MAX_BYTES: usize = 4096;
pub const RESULT_MAX_CHARS: usize = 500;

/// 리더가 낸 작업 하나. 번호는 목록 순서(1부터)다.
#[derive(Debug, Clone, Deserialize)]
pub struct TaskSpec {
    pub title: String,
    pub spec: String,
    /// 팀원 이름.
    pub assignee: String,
    #[serde(default)]
    pub deps: Vec<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize)]
pub struct NewMember {
    pub name: String,
    #[serde(default)]
    pub duty: Option<String>,
    #[serde(default)]
    pub face: Option<u8>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct PlanInput {
    pub tasks: Vec<TaskSpec>,
    #[serde(default)]
    pub new_members: Vec<NewMember>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum TaskStatus {
    Pending,
    Ready,
    Running,
    Asking,
    Done,
    Failed,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Task {
    pub id: u32,
    pub title: String,
    /// 팀 JSON(`team.upserted`·팀 목록)에는 넣지 않는다. 리더·팀원은 [`Task::detail`]로 본다.
    #[serde(skip_serializing)]
    pub spec: String,
    pub assignee: String,
    pub deps: Vec<u32>,
    pub status: TaskStatus,
    pub result: Option<String>,
}

/// `GET /api/team/tasks` 한 줄: [`Task`]에 `spec`을 더한다(팀 JSON에는 spec이 없다).
#[derive(Debug, Serialize)]
pub struct TaskDetail<'a> {
    #[serde(flatten)]
    pub task: &'a Task,
    pub spec: &'a str,
}

impl Task {
    pub fn detail(&self) -> TaskDetail<'_> {
        TaskDetail {
            task: self,
            spec: &self.spec,
        }
    }

    /// 끝나지 않은 작업(`Pending`·`Ready`·`Running`·`Asking`).
    fn open(&self) -> bool {
        !matches!(self.status, TaskStatus::Done | TaskStatus::Failed)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum PlanState {
    Proposed,
    Started,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Plan {
    pub state: PlanState,
    pub tasks: Vec<Task>,
    pub new_members: Vec<NewMember>,
}

/// 틀린 계획·보고. 코드는 리더 CLI에 `{ "error": 코드 }`로 간다.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum PlanError {
    #[error("invalid plan: {0}")]
    Invalid(&'static str),
}

impl PlanError {
    pub fn code(&self) -> &'static str {
        match self {
            PlanError::Invalid(code) => code,
        }
    }
}

fn invalid<T>(code: &'static str) -> Result<T, PlanError> {
    Err(PlanError::Invalid(code))
}

/// 제목: 1~80자, 제어 문자 없음. spec: 1~4096바이트, 제어 문자는 `\n`·`\t`만.
fn check_task_text(t: &TaskSpec) -> Result<(), PlanError> {
    let title_ok = !t.title.trim().is_empty()
        && t.title.chars().count() <= TITLE_MAX_CHARS
        && !t.title.chars().any(char::is_control);
    let spec_ok = !t.spec.trim().is_empty()
        && t.spec.len() <= SPEC_MAX_BYTES
        && !t
            .spec
            .chars()
            .any(|c| c.is_control() && c != '\n' && c != '\t');
    if title_ok && spec_ok {
        Ok(())
    } else {
        invalid("invalid_task")
    }
}

/// 새 팀원 이름·맡은 일·얼굴을 [`MemberSpec::checked`]로 맞춘다. 이름은 꼭 있어야 한다.
fn check_new_members(list: &[NewMember], members: &[&str]) -> Result<Vec<NewMember>, PlanError> {
    if list.len() > MAX_NEW_MEMBERS {
        return invalid("too_many_members");
    }
    let mut out: Vec<NewMember> = Vec::with_capacity(list.len());
    for m in list {
        let spec = MemberSpec {
            name: Some(m.name.clone()),
            duty: m.duty.clone(),
            face: m.face,
            leader: false,
            spawned: false,
        };
        let Ok(spec) = spec.checked() else {
            return invalid("invalid_task");
        };
        let Some(name) = spec.name else {
            return invalid("invalid_task");
        };
        if members.contains(&name.as_str()) || out.iter().any(|o| o.name == name) {
            return invalid("duplicate_name");
        }
        out.push(NewMember {
            name,
            duty: spec.duty,
            face: spec.face,
        });
    }
    Ok(out)
}

/// 작업 목록 검사. 번호는 목록 순서(1부터), deps는 자기보다 작은 번호만.
/// `kept`에 있는 번호는 입력을 보지 않고 그 작업을 그대로 넣는다(상태·결과 포함).
fn check_tasks(
    input: &[TaskSpec],
    members: &[&str],
    new_members: &[NewMember],
    kept: &[Task],
) -> Result<Vec<Task>, PlanError> {
    if input.len() > MAX_TASKS {
        return invalid("too_many_tasks");
    }
    if input.is_empty() {
        return invalid("invalid_task");
    }
    let mut tasks = Vec::with_capacity(input.len());
    for (i, t) in input.iter().enumerate() {
        let id = i as u32 + 1;
        if let Some(old) = kept.iter().find(|k| k.id == id) {
            tasks.push(old.clone());
            continue;
        }
        check_task_text(t)?;
        if t.deps.iter().any(|&d| d == 0 || d >= id) {
            return invalid("bad_dep");
        }
        let known = members.contains(&t.assignee.as_str())
            || new_members.iter().any(|m| m.name == t.assignee);
        if !known {
            return invalid("unknown_assignee");
        }
        let mut deps = t.deps.clone();
        deps.sort_unstable();
        deps.dedup();
        tasks.push(Task {
            id,
            title: t.title.clone(),
            spec: t.spec.clone(),
            assignee: t.assignee.clone(),
            deps,
            status: TaskStatus::Pending,
            result: None,
        });
    }
    Ok(tasks)
}

/// 결과 글: 제어 문자(`\n`·`\t` 제외)를 빼고 500자로 자른다.
fn clip_result(text: &str) -> String {
    text.chars()
        .filter(|c| !c.is_control() || *c == '\n' || *c == '\t')
        .take(RESULT_MAX_CHARS)
        .collect()
}

/// 리더가 낸 계획을 검사해 `Proposed` 계획으로 만든다. `members`는 팀의 지금 팀원 이름.
pub fn propose(input: PlanInput, members: &[&str]) -> Result<Plan, PlanError> {
    let new_members = check_new_members(&input.new_members, members)?;
    let tasks = check_tasks(&input.tasks, members, &new_members, &[])?;
    Ok(Plan {
        state: PlanState::Proposed,
        tasks,
        new_members,
    })
}

impl Plan {
    /// 새 팀원 얼굴을 팀에서 안 쓰는 것으로 맞춘다. `used` = 지금 팀원 얼굴, `members` = 지금 팀원 이름.
    /// 비었거나 겹치는 얼굴만 앞 번호부터 안 쓰는 것으로 바꾼다. 다 쓰였으면 겹쳐도 둔다. 이미 띄운(팀원 목록에 있는) 새 팀원은 그대로.
    pub fn assign_faces(&mut self, used: &[u8], members: &[&str]) {
        let faces = super::FACES;
        let mut taken: Vec<u8> = used.to_vec();
        for (i, m) in self.new_members.iter_mut().enumerate() {
            if members.contains(&m.name.as_str()) {
                continue;
            }
            let free = m.face.filter(|f| *f < faces && !taken.contains(f));
            let face = free
                .or_else(|| (0..faces).find(|f| !taken.contains(f)))
                .or(m.face)
                .unwrap_or((i % usize::from(faces)) as u8);
            m.face = Some(face);
            taken.push(face);
        }
    }

    /// 사용자가 시작했다. `Proposed`가 `Started`가 되고 deps가 다 끝난 작업이 `Ready`가 된다.
    pub fn start(&mut self) {
        self.state = PlanState::Started;
        self.open_ready();
    }

    /// 대기·준비 작업을 deps 기준으로 다시 `Pending`/`Ready`로 가른다.
    /// 확인 전(`Proposed`)에는 아무것도 열지 않는다.
    fn open_ready(&mut self) {
        if self.state != PlanState::Started {
            return;
        }
        let done: Vec<u32> = self
            .tasks
            .iter()
            .filter(|t| t.status == TaskStatus::Done)
            .map(|t| t.id)
            .collect();
        for t in &mut self.tasks {
            if matches!(t.status, TaskStatus::Pending | TaskStatus::Ready) {
                t.status = if t.deps.iter().all(|d| done.contains(d)) {
                    TaskStatus::Ready
                } else {
                    TaskStatus::Pending
                };
            }
        }
    }

    fn task_mut(&mut self, id: u32) -> Option<&mut Task> {
        self.tasks.iter_mut().find(|t| t.id == id)
    }

    /// 그 담당의 가장 작은 `Ready`. 담당이 이미 `Running`·`Asking`이면 없음(한 담당에 하나).
    pub fn next_for(&self, assignee: &str) -> Option<u32> {
        if self.state != PlanState::Started {
            return None;
        }
        let mine = || self.tasks.iter().filter(|t| t.assignee == assignee);
        if mine().any(|t| matches!(t.status, TaskStatus::Running | TaskStatus::Asking)) {
            return None;
        }
        mine()
            .filter(|t| t.status == TaskStatus::Ready)
            .map(|t| t.id)
            .min()
    }

    /// `Ready` 작업을 `Running`으로 옮긴다. 다른 상태·없는 번호는 그대로 둔다.
    pub fn run(&mut self, id: u32) {
        if let Some(t) = self.task_mut(id)
            && t.status == TaskStatus::Ready
        {
            t.status = TaskStatus::Running;
        }
    }

    /// 팀원 보고. `Running` 작업만 `Done`/`Failed`가 된다. 끝나면 deps가 다 `Done`인 `Pending`을 `Ready`로 연다.
    /// `Failed`는 의존 작업을 막는다(리더가 판단).
    pub fn finish(&mut self, id: u32, ok: bool, result: Option<String>) -> Result<(), PlanError> {
        let Some(t) = self.task_mut(id) else {
            return invalid("invalid_task");
        };
        if t.status != TaskStatus::Running {
            return invalid("invalid_task");
        }
        t.status = if ok {
            TaskStatus::Done
        } else {
            TaskStatus::Failed
        };
        t.result = result.map(|r| clip_result(&r)).filter(|r| !r.is_empty());
        if ok {
            self.open_ready();
        }
        Ok(())
    }

    /// 넣지 못한 배정: `Running` 작업만 `Failed`(결과 `result`)로 하고 `true`.
    pub fn cancel_run(&mut self, id: u32, result: &str) -> bool {
        let Some(t) = self.task_mut(id) else {
            return false;
        };
        if t.status != TaskStatus::Running {
            return false;
        }
        t.status = TaskStatus::Failed;
        t.result = Some(clip_result(result)).filter(|r| !r.is_empty());
        true
    }

    /// 리더가 이 작업으로 질문했다: `Ready` → `Asking`.
    pub fn ask(&mut self, id: u32) {
        if let Some(t) = self.task_mut(id)
            && t.status == TaskStatus::Ready
        {
            t.status = TaskStatus::Asking;
        }
    }

    /// 사용자가 답했다: `Asking` → `Ready`.
    pub fn answered(&mut self, id: u32) {
        if let Some(t) = self.task_mut(id)
            && t.status == TaskStatus::Asking
        {
            t.status = TaskStatus::Ready;
        }
    }

    /// 담당이 끝나거나 빠졌다. 끝나지 않은 작업(`Pending`·`Ready`·`Running`·`Asking`)을 모두 `Failed`로 하고
    /// 그 번호를 돌려준다(담당 없는 작업이 남지 않게).
    pub fn fail_assignee(&mut self, assignee: &str, result: &str) -> Vec<u32> {
        let result = clip_result(result);
        let mut ids = Vec::new();
        for t in &mut self.tasks {
            if t.assignee == assignee && !matches!(t.status, TaskStatus::Done | TaskStatus::Failed)
            {
                t.status = TaskStatus::Failed;
                t.result = Some(result.clone()).filter(|r| !r.is_empty());
                ids.push(t.id);
            }
        }
        ids
    }

    /// 사용자가 취소했다. 아직 넣지 않은 작업(`Pending`·`Ready`·`Asking`)과 새 팀원 목록을 지우고 `Started`로 둔다.
    /// 진행 중 작업이 남았으면 `true`. 없으면 `false`(부르는 쪽이 계획을 지운다).
    pub fn drop_open(&mut self) -> bool {
        self.tasks.retain(|t| {
            !matches!(
                t.status,
                TaskStatus::Pending | TaskStatus::Ready | TaskStatus::Asking
            )
        });
        self.new_members.clear();
        self.state = PlanState::Started;
        self.tasks.iter().any(|t| t.status == TaskStatus::Running)
    }

    /// 팀원 이름이 바뀌었다: 작업 담당과 새 팀원 이름을 바꾼다. 바뀐 것이 있으면 `true`.
    pub fn rename(&mut self, old: &str, new: &str) -> bool {
        let mut changed = false;
        for t in self.tasks.iter_mut().filter(|t| t.assignee == old) {
            t.assignee = new.to_owned();
            changed = true;
        }
        for m in self.new_members.iter_mut().filter(|m| m.name == old) {
            m.name = new.to_owned();
            changed = true;
        }
        changed
    }

    /// 끝나지 않은 작업이 있는지. 없으면 다음 계획은 1번부터 새로 시작한다.
    pub fn has_open(&self) -> bool {
        self.tasks.iter().any(Task::open)
    }

    pub fn all_done(&self) -> bool {
        !self.tasks.is_empty() && self.tasks.iter().all(|t| t.status == TaskStatus::Done)
    }

    /// 새 계획으로 바꾼다. 입력은 전체 목록이다(번호 = 순서).
    /// `Running`·`Asking`·`Done`·`Failed` 작업은 번호로만 지킨다: 입력에 그 번호가 있어야 하고(아니면
    /// `running_task_changed`) 그 자리의 입력(제목·spec·담당·deps)은 보지 않고 옛 작업을 그대로 둔다(담당이 떠났어도 된다).
    /// 나머지(`Pending`·`Ready`)는 새 작업으로 바뀐다.
    /// 확인 전(`Proposed`)이었거나 새 팀원이 있으면 `Proposed`가 되고 `true`(사용자 확인 필요)를 돌려준다.
    /// 끝나지 않은 작업이 하나도 없으면 부르는 쪽이 [`propose`]로 새 계획을 만든다.
    ///
    /// 실패하면 장부는 그대로다.
    pub fn replace(&mut self, input: PlanInput, members: &[&str]) -> Result<bool, PlanError> {
        let new_members = check_new_members(&input.new_members, members)?;
        let kept: Vec<Task> = self
            .tasks
            .iter()
            .filter(|t| !matches!(t.status, TaskStatus::Pending | TaskStatus::Ready))
            .cloned()
            .collect();
        if kept.iter().any(|t| t.id as usize > input.tasks.len()) {
            return invalid("running_task_changed");
        }
        let tasks = check_tasks(&input.tasks, members, &new_members, &kept)?;
        let again = self.state == PlanState::Proposed || !new_members.is_empty();
        self.tasks = tasks;
        self.new_members = new_members;
        if again {
            self.state = PlanState::Proposed;
        } else {
            self.open_ready();
        }
        Ok(again)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ts(assignee: &str, deps: &[u32]) -> TaskSpec {
        TaskSpec {
            title: "t".into(),
            spec: "s".into(),
            assignee: assignee.into(),
            deps: deps.to_vec(),
        }
    }

    fn nm(name: &str) -> NewMember {
        NewMember {
            name: name.into(),
            duty: None,
            face: None,
        }
    }

    fn faced(name: &str, face: Option<u8>) -> NewMember {
        NewMember { face, ..nm(name) }
    }

    fn faces_of(plan: &Plan) -> Vec<Option<u8>> {
        plan.new_members.iter().map(|m| m.face).collect()
    }

    #[test]
    fn assign_faces_skips_used_and_each_other() {
        let new = vec![
            faced("a", None),
            faced("b", Some(1)),
            faced("c", Some(5)),
            faced("d", Some(5)),
        ];
        let tasks = vec![ts("a", &[])];
        let mut plan = propose(input(tasks, new), &["lead"]).unwrap();
        plan.assign_faces(&[0, 1], &["lead"]);
        assert_eq!(faces_of(&plan), [Some(2), Some(3), Some(5), Some(4)]);
    }

    #[test]
    fn assign_faces_wraps_when_all_used() {
        let used: Vec<u8> = (0..super::super::FACES).collect();
        let mut plan = propose(input(vec![ts("a", &[])], vec![nm("a"), nm("b")]), &[]).unwrap();
        plan.assign_faces(&used, &[]);
        assert!(faces_of(&plan).iter().all(Option::is_some));
    }

    #[test]
    fn assign_faces_leaves_members_already_in_the_team() {
        let mut plan = propose(input(vec![ts("a", &[])], vec![nm("a")]), &[]).unwrap();
        plan.new_members[0].face = Some(0);
        // 이미 띄운 새 팀원(팀원 목록에 있음)은 그 얼굴이 used에 있어도 그대로 둔다.
        plan.assign_faces(&[0], &["a"]);
        assert_eq!(faces_of(&plan), [Some(0)]);
    }

    fn input(tasks: Vec<TaskSpec>, new_members: Vec<NewMember>) -> PlanInput {
        PlanInput { tasks, new_members }
    }

    fn code<T: std::fmt::Debug>(r: Result<T, PlanError>) -> &'static str {
        r.unwrap_err().code()
    }

    fn status(p: &Plan) -> Vec<TaskStatus> {
        p.tasks.iter().map(|t| t.status).collect()
    }

    fn started(tasks: Vec<TaskSpec>) -> Plan {
        let mut p = propose(input(tasks, vec![]), &["api", "ui"]).unwrap();
        p.start();
        p
    }

    #[test]
    fn propose_numbers_tasks_from_one_and_checks_assignees() {
        let p = propose(
            input(vec![ts("api", &[]), ts("ui", &[1])], vec![nm("ui")]),
            &["api"],
        )
        .unwrap();
        let ids: Vec<u32> = p.tasks.iter().map(|t| t.id).collect();
        assert_eq!(ids, [1, 2]);
        assert_eq!(p.state, PlanState::Proposed);
        assert_eq!(p.new_members.len(), 1);
        let bad = propose(input(vec![ts("db", &[])], vec![]), &["api"]);
        assert_eq!(bad, Err(PlanError::Invalid("unknown_assignee")));
    }

    #[test]
    fn deps_must_point_backwards() {
        let m = ["api"];
        let fwd = propose(input(vec![ts("api", &[2]), ts("api", &[])], vec![]), &m);
        assert_eq!(code(fwd), "bad_dep");
        let own = propose(input(vec![ts("api", &[1])], vec![]), &m);
        assert_eq!(code(own), "bad_dep");
        let zero = propose(input(vec![ts("api", &[0])], vec![]), &m);
        assert_eq!(code(zero), "bad_dep");
    }

    #[test]
    fn limits() {
        let m = ["api"];
        let many = vec![ts("api", &[]); MAX_TASKS + 1];
        assert_eq!(code(propose(input(many, vec![]), &m)), "too_many_tasks");
        assert!(propose(input(vec![ts("api", &[]); MAX_TASKS], vec![]), &m).is_ok());
        let crew: Vec<NewMember> = (0..7).map(|i| nm(&format!("n{i}"))).collect();
        assert_eq!(
            code(propose(input(vec![ts("api", &[])], crew), &m)),
            "too_many_members"
        );
        let long = TaskSpec {
            title: "가".repeat(81),
            ..ts("api", &[])
        };
        let empty = TaskSpec {
            title: String::new(),
            ..ts("api", &[])
        };
        let big = TaskSpec {
            spec: "a".repeat(4097),
            ..ts("api", &[])
        };
        let ctl = TaskSpec {
            title: "a\nb".into(),
            ..ts("api", &[])
        };
        let ctl_spec = TaskSpec {
            spec: "a\u{1b}".into(),
            ..ts("api", &[])
        };
        for bad in [long, empty, big, ctl, ctl_spec] {
            assert_eq!(code(propose(input(vec![bad], vec![]), &m)), "invalid_task");
        }
        let ok = TaskSpec {
            title: "가".repeat(80),
            spec: "줄\n바꿈\t탭".into(),
            ..ts("api", &[])
        };
        assert!(propose(input(vec![ok], vec![]), &m).is_ok());
        assert_eq!(code(propose(input(vec![], vec![]), &m)), "invalid_task");
        let dup = propose(input(vec![ts("api", &[])], vec![nm("api")]), &m);
        assert_eq!(code(dup), "duplicate_name");
        let dup = propose(input(vec![ts("x", &[])], vec![nm("x"), nm("x")]), &m);
        assert_eq!(code(dup), "duplicate_name");
        let bad_name = propose(input(vec![ts("all", &[])], vec![nm("all")]), &m);
        assert_eq!(code(bad_name), "invalid_task");
    }

    #[test]
    fn start_opens_tasks_without_deps_and_finish_opens_dependents() {
        use TaskStatus::*;
        let mut p = started(vec![ts("api", &[]), ts("ui", &[1]), ts("api", &[1, 2])]);
        assert_eq!(status(&p), [Ready, Pending, Pending]);
        p.run(1);
        p.finish(1, true, Some("ok".into())).unwrap();
        assert_eq!(status(&p), [Done, Ready, Pending]);
        assert_eq!(p.tasks[0].result.as_deref(), Some("ok"));
        p.run(2);
        p.finish(2, true, None).unwrap();
        assert_eq!(status(&p), [Done, Done, Ready]);
        assert!(!p.all_done());
        p.run(3);
        p.finish(3, true, None).unwrap();
        assert!(p.all_done());
    }

    #[test]
    fn finish_only_accepts_running_tasks_and_clips_result() {
        let mut p = started(vec![ts("api", &[]), ts("api", &[1])]);
        assert_eq!(code(p.finish(1, true, None)), "invalid_task");
        assert_eq!(code(p.finish(9, true, None)), "invalid_task");
        p.run(1);
        p.finish(1, false, Some(format!("{}\u{7}", "가".repeat(600))))
            .unwrap();
        assert_eq!(p.tasks[0].result.as_ref().unwrap().chars().count(), 500);
        assert_eq!(code(p.finish(1, true, None)), "invalid_task");
    }

    #[test]
    fn one_task_at_a_time_per_assignee() {
        let mut p = started(vec![ts("api", &[]), ts("api", &[])]);
        assert_eq!(p.next_for("api"), Some(1));
        assert_eq!(p.next_for("ui"), None);
        p.run(1);
        assert_eq!(p.next_for("api"), None);
        p.finish(1, true, None).unwrap();
        assert_eq!(p.next_for("api"), Some(2));
    }

    #[test]
    fn ask_blocks_assignee_until_answered() {
        use TaskStatus::*;
        let mut p = started(vec![ts("api", &[]), ts("api", &[])]);
        p.ask(1);
        assert_eq!(status(&p), [Asking, Ready]);
        assert_eq!(p.next_for("api"), None);
        p.answered(1);
        assert_eq!(status(&p), [Ready, Ready]);
        assert_eq!(p.next_for("api"), Some(1));
    }

    #[test]
    fn failed_task_blocks_dependents() {
        use TaskStatus::*;
        let mut p = started(vec![ts("api", &[]), ts("ui", &[1])]);
        p.run(1);
        p.finish(1, false, Some("막힘".into())).unwrap();
        assert_eq!(status(&p), [Failed, Pending]);
        assert_eq!(p.next_for("ui"), None);
        assert!(!p.all_done());
    }

    #[test]
    fn cancel_run_fails_only_running() {
        use TaskStatus::*;
        let mut p = started(vec![ts("api", &[]), ts("ui", &[])]);
        p.run(1);
        assert!(p.cancel_run(1, "배정 취소"));
        assert!(!p.cancel_run(2, "배정 취소"));
        assert!(!p.cancel_run(9, "배정 취소"));
        assert_eq!(status(&p), [Failed, Ready]);
        assert_eq!(p.tasks[0].result.as_deref(), Some("배정 취소"));
    }

    #[test]
    fn fail_assignee_marks_every_open_task() {
        use TaskStatus::*;
        let mut p = started(vec![
            ts("api", &[]),
            ts("api", &[]),
            ts("ui", &[]),
            ts("api", &[1]),
            ts("api", &[]),
            ts("api", &[]),
        ]);
        p.run(1);
        p.ask(2);
        p.run(3);
        p.run(6);
        p.finish(6, true, None).unwrap();
        assert_eq!(status(&p), [Running, Asking, Running, Pending, Ready, Done]);
        let ids = p.fail_assignee("api", "팀원이 끝남");
        // 끝난 작업만 남기고 진행·질문·대기·준비 모두 실패.
        assert_eq!(ids, [1, 2, 4, 5]);
        assert_eq!(status(&p), [Failed, Failed, Running, Failed, Failed, Done]);
        assert_eq!(p.tasks[3].result.as_deref(), Some("팀원이 끝남"));
        assert!(p.fail_assignee("api", "x").is_empty());
    }

    #[test]
    fn replace_keeps_running_and_done_and_asks_again_for_new_members() {
        use TaskStatus::*;
        let m = ["api", "ui"];
        let mut p = started(vec![ts("api", &[]), ts("ui", &[1]), ts("api", &[2])]);
        p.run(1);
        p.finish(1, true, Some("끝".into())).unwrap();
        p.run(2);
        // 돌고 있는 2번이 빠지면 거절, 장부는 그대로.
        let before = p.clone();
        let short = input(vec![ts("api", &[])], vec![]);
        assert_eq!(code(p.replace(short, &m)), "running_task_changed");
        assert_eq!(p, before);
        // 남은 3번만 바꾸고 4번을 더한다. 새 팀원 없음 → Started 그대로.
        let mut t3 = ts("ui", &[1, 2]);
        t3.title = "다른".into();
        let again = p
            .replace(
                input(
                    vec![ts("api", &[]), ts("ui", &[1]), t3, ts("api", &[3])],
                    vec![],
                ),
                &m,
            )
            .unwrap();
        assert!(!again);
        assert_eq!(p.state, PlanState::Started);
        assert_eq!(status(&p), [Done, Running, Pending, Pending]);
        assert_eq!(p.tasks[0].result.as_deref(), Some("끝"));
        assert_eq!(p.tasks[2].title, "다른");
        // 새 팀원이 있으면 다시 확인.
        let again = p
            .replace(
                input(
                    vec![ts("api", &[]), ts("ui", &[1]), ts("db", &[2])],
                    vec![nm("db")],
                ),
                &m,
            )
            .unwrap();
        assert!(again);
        assert_eq!(p.state, PlanState::Proposed);
        assert_eq!(p.new_members, [nm("db")]);
        assert_eq!(status(&p), [Done, Running, Pending]);
        // 다시 시작해도 돌고 있는 것은 건드리지 않는다.
        p.start();
        assert_eq!(status(&p), [Done, Running, Pending]);
    }

    #[test]
    fn replace_keeps_asking_task() {
        use TaskStatus::*;
        let m = ["api"];
        let mut p = started(vec![ts("api", &[]), ts("api", &[])]);
        p.ask(1);
        let changed = input(vec![], vec![]);
        assert_eq!(
            code(p.replace(changed, &["api", "ui"])),
            "running_task_changed"
        );
        assert_eq!(status(&p), [Asking, Ready]);
        let same = input(vec![ts("api", &[]), ts("api", &[1])], vec![]);
        assert!(!p.replace(same, &m).unwrap());
        assert_eq!(status(&p), [Asking, Pending]);
    }

    #[test]
    fn replace_again_while_reproposed_keeps_progress_and_blocks_assignment() {
        use TaskStatus::*;
        let m = ["api", "ui"];
        let mut p = started(vec![ts("api", &[]), ts("ui", &[]), ts("api", &[1])]);
        p.run(1);
        p.finish(1, true, None).unwrap();
        p.run(2);
        let with_db = || {
            input(
                vec![
                    ts("api", &[]),
                    ts("ui", &[]),
                    ts("api", &[1]),
                    ts("db", &[2]),
                ],
                vec![nm("db")],
            )
        };
        assert!(p.replace(with_db(), &m).unwrap());
        assert_eq!(p.state, PlanState::Proposed);
        assert_eq!(status(&p), [Done, Running, Pending, Pending]);
        // 확인 전: 두 번째 replace도 진행 중 작업을 지킨다.
        let before = p.clone();
        let bad = input(vec![ts("api", &[])], vec![]);
        assert_eq!(code(p.replace(bad, &m)), "running_task_changed");
        assert_eq!(p, before);
        assert!(p.replace(with_db(), &m).unwrap());
        assert_eq!(status(&p), [Done, Running, Pending, Pending]);
        // 확인 전에는 끝나도 다음을 열거나 배정하지 않는다.
        p.finish(2, true, None).unwrap();
        assert_eq!(status(&p), [Done, Done, Pending, Pending]);
        assert_eq!(p.next_for("api"), None);
        // 시작하면 deps 기준으로 열린다.
        p.start();
        assert_eq!(status(&p), [Done, Done, Ready, Ready]);
        assert_eq!(p.next_for("api"), Some(3));
    }

    #[test]
    fn start_after_reproposal_leaves_running_alone() {
        use TaskStatus::*;
        let m = ["api", "ui"];
        let mut p = started(vec![ts("api", &[]), ts("ui", &[1])]);
        p.run(1);
        p.replace(
            input(
                vec![ts("api", &[]), ts("ui", &[1]), ts("db", &[])],
                vec![nm("db")],
            ),
            &m,
        )
        .unwrap();
        p.start();
        assert_eq!(status(&p), [Running, Pending, Ready]);
    }

    #[test]
    fn blank_title_or_spec_is_invalid() {
        for (title, spec) in [("  ", "s"), ("t", " \n\t")] {
            let t = TaskSpec {
                title: title.into(),
                spec: spec.into(),
                ..ts("api", &[])
            };
            assert_eq!(
                code(propose(input(vec![t], vec![]), &["api"])),
                "invalid_task"
            );
        }
    }

    #[test]
    fn replace_while_proposed_swaps_everything() {
        let mut p = propose(input(vec![ts("api", &[])], vec![]), &["api"]).unwrap();
        let again = p
            .replace(
                input(vec![ts("api", &[]), ts("api", &[1])], vec![]),
                &["api"],
            )
            .unwrap();
        assert!(again);
        assert_eq!(p.state, PlanState::Proposed);
        assert_eq!(p.tasks.len(), 2);
    }

    #[test]
    fn drop_open_keeps_only_started_work() {
        let mut p = started(vec![
            ts("api", &[]),
            ts("ui", &[]),
            ts("api", &[1]),
            ts("ui", &[]),
        ]);
        p.run(1);
        p.run(2);
        p.finish(2, true, None).unwrap();
        p.ask(4);
        let kept = p.drop_open();
        assert!(kept);
        // 질문 중(아직 넣지 않은) 4번도 지운다.
        let ids: Vec<u32> = p.tasks.iter().map(|t| t.id).collect();
        assert_eq!(ids, [1, 2]);
        assert_eq!(p.state, PlanState::Started);
        assert!(p.new_members.is_empty());

        // 다시 제안된 계획도 진행 중 작업은 남기고 시작 상태로 돌아간다.
        let mut p = started(vec![ts("api", &[])]);
        p.run(1);
        p.replace(
            input(vec![ts("api", &[]), ts("qa", &[])], vec![nm("qa")]),
            &["api", "ui"],
        )
        .unwrap();
        assert_eq!(p.state, PlanState::Proposed);
        assert!(p.drop_open());
        assert_eq!(p.state, PlanState::Started);
        assert_eq!(status(&p), [TaskStatus::Running]);

        // 진행 중이 없으면 false(끝난 작업만 남아도).
        let mut p = propose(input(vec![ts("api", &[])], vec![]), &["api"]).unwrap();
        assert!(!p.drop_open());
        assert!(p.tasks.is_empty());
        let mut p = started(vec![ts("api", &[]), ts("ui", &[])]);
        p.run(1);
        p.finish(1, true, None).unwrap();
        assert!(!p.drop_open());
    }

    #[test]
    fn serializes_snake_case_without_spec_and_detail_has_it() {
        let p = started(vec![ts("api", &[])]);
        let v = serde_json::to_value(&p).unwrap();
        assert_eq!(v["state"], "started");
        assert_eq!(v["tasks"][0]["status"], "ready");
        assert!(v["tasks"][0].get("spec").is_none(), "{v}");
        assert_eq!(v["tasks"][0]["assignee"], "api");
        assert!(v["tasks"][0]["result"].is_null());
        let d = serde_json::to_value(p.tasks[0].detail()).unwrap();
        assert_eq!(d["spec"], "s");
        assert_eq!(d["id"], 1);
        assert_eq!(d["status"], "ready");
    }

    #[test]
    fn replace_keeps_closed_tasks_by_number_and_ignores_their_input() {
        use TaskStatus::*;
        let mut p = started(vec![ts("api", &[]), ts("ui", &[]), ts("ui", &[1])]);
        p.run(1);
        p.finish(1, true, Some("끝".into())).unwrap();
        p.run(2);
        // api가 팀을 떠났다: 1번 담당이 지금 팀원이 아니어도, 내용을 바꿔도 받는다(옛 내용 그대로).
        let mut gone = ts("api", &[]);
        gone.title = "바뀐 제목".into();
        let mut run2 = ts("nobody", &[]);
        run2.spec = "다른 spec".into();
        let again = p
            .replace(input(vec![gone, run2, ts("ui", &[1])], vec![]), &["ui"])
            .unwrap();
        assert!(!again);
        assert_eq!(status(&p), [Done, Running, Ready]);
        assert_eq!(p.tasks[0].title, "t");
        assert_eq!(p.tasks[0].assignee, "api");
        assert_eq!(p.tasks[0].result.as_deref(), Some("끝"));
        assert_eq!(p.tasks[1].spec, "s");
        assert_eq!(p.tasks[1].assignee, "ui");
        // 열린 작업이 있는지.
        assert!(p.has_open());
        p.finish(2, true, None).unwrap();
        p.run(3);
        p.finish(3, false, None).unwrap();
        assert!(!p.has_open());
    }
}
