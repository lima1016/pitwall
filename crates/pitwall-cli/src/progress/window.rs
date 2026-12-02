//! 진행 창 그리기 (Windows, DESIGN.md M6.10). winsafe 창 하나에 안쪽은 GDI로 직접 그린다.
//! 버튼도 직접 그려 라이트·다크 모두 같은 모양이다. 일하는 쪽은 다른 스레드에서 [`Control`]로
//! 알림을 보내고, 버튼은 채널로 돌려받는다.

use super::Control;
use super::model::{Action, Board, Event, LaneState, Report, Tone};
use super::text::{self, Job, Lang};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use winsafe::{self as w, co, gui, prelude::*};

/// 창 안쪽 크기(논리 픽셀). 내용에 따라 바뀌지 않는다.
const W: i32 = 460;
const H: i32 = 266;
const PAD_X: i32 = 22;
const LANE_Y: i32 = 72;
const LANE_STEP: i32 = 24;
const STATUS_Y: i32 = LANE_Y + 4 * LANE_STEP + 6;
const RULE_Y: i32 = STATUS_Y + 30;
const FOOT_Y: i32 = RULE_Y + 12;
const BTN_H: i32 = 26;
const BTN_GAP: i32 = 6;
const BTN_PAD: i32 = 12;
const TIMER_ID: usize = 1;

struct Palette {
    bg: w::COLORREF,
    fg: w::COLORREF,
    fg2: w::COLORREF,
    muted: w::COLORREF,
    track: w::COLORREF,
    done: w::COLORREF,
    orange: w::COLORREF,
    orange_dim: w::COLORREF,
    bad: w::COLORREF,
    ok: w::COLORREF,
    rule: w::COLORREF,
    btn: w::COLORREF,
    btn_hover: w::COLORREF,
    btn_line: w::COLORREF,
}

const fn rgb(hex: u32) -> w::COLORREF {
    w::COLORREF::from_rgb((hex >> 16) as u8, (hex >> 8) as u8, hex as u8)
}

const LIGHT: Palette = Palette {
    bg: rgb(0xF7F7F8),
    fg: rgb(0x0B0C0D),
    fg2: rgb(0x3C4048),
    muted: rgb(0x6B7079),
    track: rgb(0xE3E5E8),
    done: rgb(0x0B0C0D),
    orange: rgb(0xFB923C),
    orange_dim: rgb(0xF9D9BF),
    bad: rgb(0xDC2626),
    ok: rgb(0x16A34A),
    rule: rgb(0xE5E6E9),
    btn: rgb(0xFFFFFF),
    btn_hover: rgb(0xEEEFF1),
    btn_line: rgb(0xD4D6DA),
};

const DARK: Palette = Palette {
    bg: rgb(0x1F2028),
    fg: rgb(0xF4F4F5),
    fg2: rgb(0xD6D7E0),
    muted: rgb(0x9097A8),
    track: rgb(0x33353F),
    done: rgb(0xF4F4F5),
    orange: rgb(0xFB923C),
    orange_dim: rgb(0x6A4A35),
    bad: rgb(0xF87171),
    ok: rgb(0x4ADE80),
    rule: rgb(0x30323C),
    btn: rgb(0x2A2C36),
    btn_hover: rgb(0x353845),
    btn_line: rgb(0x3E4150),
};

/// Windows 앱 모드가 다크인지 (`AppsUseLightTheme` = 0). 못 읽으면 라이트.
fn dark_mode() -> bool {
    w::HKEY::CURRENT_USER
        .RegGetValue(
            Some(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"),
            Some("AppsUseLightTheme"),
            co::RRF::RT_REG_DWORD,
        )
        .map(|v| matches!(v, w::RegistryValue::Dword(0)))
        .unwrap_or(false)
}

/// Windows 표시 언어가 한국어인지 (`HKCU\Control Panel\International\LocaleName`).
pub fn system_is_korean() -> bool {
    w::HKEY::CURRENT_USER
        .RegGetValue(
            Some(r"Control Panel\International"),
            Some("LocaleName"),
            co::RRF::RT_REG_SZ,
        )
        .map(|v| matches!(v, w::RegistryValue::Sz(s) if s.to_ascii_lowercase().starts_with("ko")))
        .unwrap_or(false)
}

struct Shared {
    board: Board,
    started: Instant,
    blink: bool,
    copied_until: Option<Instant>,
    log: Vec<String>,
    /// 마지막으로 그린 버튼 자리(물리 픽셀). 끝나기 전에는 비어 있다.
    hits: Vec<(Action, w::RECT)>,
    hover: Option<Action>,
}

fn lock(s: &Mutex<Shared>) -> std::sync::MutexGuard<'_, Shared> {
    s.lock().unwrap_or_else(|e| e.into_inner())
}

/// 일하는 스레드 쪽 손잡이.
struct WinControl {
    /// 창 손잡이는 Sync가 아니라서 잠가 둔다(다른 스레드에서는 run_ui_thread만 부른다).
    wnd: Mutex<gui::WindowMain>,
    shared: Arc<Mutex<Shared>>,
    actions: Mutex<Receiver<Action>>,
}

impl WinControl {
    fn wnd(&self) -> gui::WindowMain {
        self.wnd.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }
}

impl Report for WinControl {
    fn send(&self, event: Event) {
        {
            let mut s = lock(&self.shared);
            let elapsed = s.started.elapsed();
            if event == Event::Reset {
                s.started = Instant::now();
                s.log.clear();
                s.hits.clear();
            }
            s.board.apply(&event, elapsed);
        }
        let wnd = self.wnd();
        wnd.clone().run_ui_thread(move || {
            let _ = wnd.hwnd().InvalidateRect(None, false);
            Ok(())
        });
    }

    fn log(&self, line: &str) {
        lock(&self.shared).log.push(line.to_owned());
    }
}

impl Control for WinControl {
    fn wait_action(&self) -> Action {
        self.actions
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .recv()
            .unwrap_or(Action::Close)
    }

    fn close(&self) {
        let wnd = self.wnd();
        wnd.clone().run_ui_thread(move || {
            wnd.close();
            Ok(())
        });
    }
}

/// 버튼 하나를 눌렀다. 끝나기 전에는 아무것도 하지 않는다.
fn press(a: Action, wnd: &gui::WindowMain, shared: &Mutex<Shared>, tx: &Sender<Action>) {
    if !lock(shared).board.can_close() {
        return;
    }
    match a {
        Action::CopyLog => {
            let text = lock(shared).log.join("\r\n");
            copy_to_clipboard(wnd.hwnd(), &text);
            lock(shared).copied_until = Some(Instant::now() + Duration::from_secs(2));
            let _ = wnd.hwnd().InvalidateRect(None, false);
        }
        Action::OpenLogs => open_logs(),
        Action::Retry | Action::Close => {
            let _ = tx.send(a);
            if a == Action::Close {
                let _ = wnd.hwnd().DestroyWindow();
            }
        }
    }
}

fn hit(shared: &Mutex<Shared>, x: i32, y: i32) -> Option<Action> {
    lock(shared)
        .hits
        .iter()
        .find(|(_, r)| x >= r.left && x < r.right && y >= r.top && y < r.bottom)
        .map(|(a, _)| *a)
}

/// 창을 띄우고 `task`를 다른 스레드에서 돌린다. 창이 닫힌 뒤 `task`가 끝날 때까지 기다린다.
/// 창을 만들지 못하면 None(부르는 쪽이 창 없이 한다).
pub fn show<F>(job: &Job, lang: Lang, task: F) -> Option<()>
where
    F: FnOnce(&dyn Control) + Send + 'static,
{
    let dark = dark_mode();
    let pal: &'static Palette = if dark { &DARK } else { &LIGHT };
    let wnd = gui::WindowMain::new(gui::WindowMainOpts {
        title: job.window_title(lang),
        size: gui::dpi(W, H),
        style: co::WS::CAPTION
            | co::WS::SYSMENU
            | co::WS::MINIMIZEBOX
            | co::WS::CLIPCHILDREN
            | co::WS::VISIBLE,
        ..Default::default()
    });

    let (tx, rx) = mpsc::channel::<Action>();
    let shared = Arc::new(Mutex::new(Shared {
        board: Board::new(4),
        started: Instant::now(),
        blink: false,
        copied_until: None,
        log: Vec::new(),
        hits: Vec::new(),
        hover: None,
    }));

    let job_title = job.title(lang);
    let job_sub = job.sub();
    let steps = job.steps(lang);

    let worker: Arc<Mutex<Option<std::thread::JoinHandle<()>>>> = Arc::new(Mutex::new(None));
    let task = Mutex::new(Some(task));
    let rx = Mutex::new(Some(rx));
    {
        let wnd2 = wnd.clone();
        let shared = shared.clone();
        let worker = worker.clone();
        wnd.on().wm_create(move |_| {
            if dark {
                let _ = wnd2
                    .hwnd()
                    .DwmSetWindowAttribute(w::DwmAttr::UseImmersiveDarkMode(true));
            }
            let _ = wnd2.hwnd().SetTimer(TIMER_ID, 500, None);
            wnd2.hwnd().SetForegroundWindow();
            let actions = rx
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .take()
                .unwrap_or_else(|| mpsc::channel().1);
            let ctl = WinControl {
                wnd: Mutex::new(wnd2.clone()),
                shared: shared.clone(),
                actions: Mutex::new(actions),
            };
            if let Some(task) = task.lock().unwrap_or_else(|e| e.into_inner()).take() {
                let h = std::thread::spawn(move || task(&ctl));
                *worker.lock().unwrap_or_else(|e| e.into_inner()) = Some(h);
            }
            Ok(0)
        });
    }
    {
        let wnd2 = wnd.clone();
        let shared = shared.clone();
        wnd.on().wm_timer(TIMER_ID, move || {
            {
                let mut s = lock(&shared);
                s.blink = !s.blink;
            }
            let _ = wnd2.hwnd().InvalidateRect(None, false);
            Ok(())
        });
    }
    {
        let wnd2 = wnd.clone();
        let shared = shared.clone();
        let tx = tx.clone();
        wnd.on().wm_l_button_up(move |p| {
            if let Some(a) = hit(&shared, p.coords.x, p.coords.y) {
                press(a, &wnd2, &shared, &tx);
            }
            Ok(())
        });
    }
    {
        let wnd2 = wnd.clone();
        let shared = shared.clone();
        wnd.on().wm_mouse_move(move |p| {
            let h = hit(&shared, p.coords.x, p.coords.y);
            let changed = {
                let mut s = lock(&shared);
                let changed = s.hover != h;
                s.hover = h;
                changed
            };
            if changed {
                let _ = wnd2.hwnd().InvalidateRect(None, false);
            }
            Ok(())
        });
    }
    {
        // Enter·Esc는 끝났을 때만 [닫기]와 같다.
        let wnd2 = wnd.clone();
        let shared = shared.clone();
        let tx = tx.clone();
        wnd.on().wm_key_down(move |k| {
            if matches!(k.vkey_code, co::VK::RETURN | co::VK::ESCAPE) {
                press(Action::Close, &wnd2, &shared, &tx);
            }
            Ok(())
        });
    }
    {
        let shared = shared.clone();
        let tx = tx.clone();
        let wnd2 = wnd.clone();
        wnd.on().wm_close(move || {
            // 작업 중에는 닫지 않는다. 끝났으면 [닫기]와 같다.
            press(Action::Close, &wnd2, &shared, &tx);
            Ok(())
        });
    }
    {
        let wnd2 = wnd.clone();
        let shared = shared.clone();
        wnd.on().wm_erase_bkgnd(move |_| Ok(1));
        wnd.on().wm_paint(move || {
            let hwnd = wnd2.hwnd();
            let ps = hwnd.BeginPaint()?;
            let mut s = lock(&shared);
            paint(&ps, hwnd, pal, &mut s, job_title, &job_sub, &steps, lang);
            Ok(())
        });
    }

    let started = wnd.run_main(None).is_ok();
    let h = worker.lock().unwrap_or_else(|e| e.into_inner()).take();
    match h {
        Some(h) => {
            let _ = h.join();
            Some(())
        }
        None if started => Some(()),
        None => None,
    }
}

fn copy_to_clipboard(hwnd: &w::HWND, text: &str) {
    let data: Vec<u8> = text
        .encode_utf16()
        .chain(Some(0))
        .flat_map(u16::to_le_bytes)
        .collect();
    if let Ok(clip) = hwnd.OpenClipboard() {
        let _ = clip.EmptyClipboard();
        let _ = clip.SetClipboardData(co::CF::UNICODETEXT, &data);
    }
}

fn open_logs() {
    if let Some(dir) = super::logs_dir() {
        let _ = std::fs::create_dir_all(&dir);
        let _ = std::process::Command::new("explorer").arg(dir).spawn();
    }
}

type Font = w::guard::DeleteObjectGuard<w::HFONT>;

fn font(height: i32, weight: co::FW, face: &str) -> Option<Font> {
    let mut lf = w::LOGFONT::new_face(-gui::dpi_x(height), face);
    lf.lfWeight = weight;
    lf.lfQuality = co::QUALITY::CLEARTYPE;
    w::HFONT::CreateFontIndirect(&lf).ok()
}

/// 논리 픽셀 사각형 → 물리 픽셀.
fn rect(x: i32, y: i32, wd: i32, ht: i32) -> w::RECT {
    w::RECT {
        left: gui::dpi_x(x),
        top: gui::dpi_x(y),
        right: gui::dpi_x(x + wd),
        bottom: gui::dpi_x(y + ht),
    }
}

/// 둥근 사각형 하나(물리 픽셀). `line`이 있으면 테두리.
fn round(hdc: &w::HDC, rc: w::RECT, radius: i32, fill: w::COLORREF, line: Option<w::COLORREF>) {
    if rc.right <= rc.left {
        return;
    }
    if let (Ok(brush), Ok(pen)) = (
        w::HBRUSH::CreateSolidBrush(fill),
        w::HPEN::CreatePen(co::PS::SOLID, 1, line.unwrap_or(fill)),
    ) {
        let _b = hdc.SelectObject(&*brush);
        let _p = hdc.SelectObject(&*pen);
        let _ = hdc.RoundRect(rc, w::SIZE::with(radius, radius));
    }
}

/// 둥근 막대 하나(논리 픽셀, `fill` 비율만큼 `color`, 나머지는 `track`).
#[allow(clippy::too_many_arguments)]
fn bar(
    hdc: &w::HDC,
    x: i32,
    y: i32,
    wd: i32,
    ht: i32,
    fill: f32,
    color: w::COLORREF,
    track: w::COLORREF,
) {
    let full = rect(x, y, wd, ht);
    let r = gui::dpi_x(ht);
    round(hdc, full, r, track, None);
    if fill > 0.0 {
        let mut f = full;
        f.right = f.left + ((f.right - f.left) as f32 * fill.clamp(0.0, 1.0)).round() as i32;
        round(hdc, f, r, color, None);
    }
}

fn text(hdc: &w::HDC, f: &Option<Font>, color: w::COLORREF, rc: w::RECT, s: &str, fmt: co::DT) {
    let mut rc = rc;
    if let Some(f) = f
        && let Ok(_g) = hdc.SelectObject(&**f)
    {
        let _ = hdc.SetTextColor(color);
        let _ = hdc.DrawText(s, &mut rc, fmt | co::DT::SINGLELINE | co::DT::NOPREFIX);
    }
}

#[allow(clippy::too_many_arguments)]
fn paint(
    ps: &w::guard::EndPaintGuard,
    hwnd: &w::HWND,
    pal: &Palette,
    s: &mut Shared,
    title: &str,
    sub: &str,
    steps: &[&str; 4],
    lang: Lang,
) {
    let Ok(client) = hwnd.GetClientRect() else {
        return;
    };
    // 깜빡이지 않게 메모리에 그린 뒤 한 번에 옮긴다.
    let Ok(mem) = ps.CreateCompatibleDC() else {
        return;
    };
    let Ok(bmp) = ps.CreateCompatibleBitmap(client.right, client.bottom) else {
        return;
    };
    let Ok(_sel) = mem.SelectObject(&*bmp) else {
        return;
    };
    let hdc: &w::HDC = &mem;

    if let Ok(bg) = w::HBRUSH::CreateSolidBrush(pal.bg) {
        let _ = hdc.FillRect(client, &bg);
    }
    let _ = hdc.SetBkMode(co::BKMODE::TRANSPARENT);
    let f_title = font(15, co::FW::SEMIBOLD, "Segoe UI");
    let f_body = font(13, co::FW::NORMAL, "Segoe UI");
    let f_bold = font(13, co::FW::SEMIBOLD, "Segoe UI");
    let f_btn = font(12, co::FW::NORMAL, "Segoe UI");
    let f_mono = font(12, co::FW::NORMAL, "Consolas");
    let left = co::DT::LEFT | co::DT::VCENTER;

    // 머리: 심볼(막대 세 개) + 제목 + 둘째 줄.
    bar(hdc, PAD_X, 21, 34, 5, 1.0, pal.done, pal.done);
    bar(hdc, PAD_X, 29, 22, 5, 1.0, pal.done, pal.done);
    bar(hdc, PAD_X, 37, 13, 5, 1.0, pal.orange, pal.orange);
    text(
        hdc,
        &f_title,
        pal.fg,
        rect(68, 14, W - 68 - PAD_X, 22),
        title,
        left | co::DT::END_ELLIPSIS,
    );
    text(
        hdc,
        &f_mono,
        pal.muted,
        rect(68, 37, W - 68 - PAD_X, 18),
        sub,
        left | co::DT::PATH_ELLIPSIS,
    );

    // 단계 막대.
    for (i, lane) in s.board.lanes.iter().enumerate() {
        let y = LANE_Y + i as i32 * LANE_STEP;
        let (name_color, name_font) = match lane.state {
            LaneState::Pending => (pal.muted, &f_body),
            LaneState::Done => (pal.fg2, &f_body),
            LaneState::Run | LaneState::Wait => (pal.fg, &f_bold),
            LaneState::Fail => (pal.bad, &f_bold),
        };
        text(
            hdc,
            name_font,
            name_color,
            rect(PAD_X, y, 154, 20),
            steps[i],
            left | co::DT::END_ELLIPSIS,
        );
        let (fill, color) = match (lane.state, lane.fill) {
            (LaneState::Pending, _) => (0.0, pal.track),
            (LaneState::Run, Some(f)) => (f, pal.orange),
            (LaneState::Run, None) => (1.0, pal.orange),
            (LaneState::Wait, _) => (1.0, if s.blink { pal.orange_dim } else { pal.orange }),
            (LaneState::Done, _) => (1.0, pal.done),
            (LaneState::Fail, _) => (1.0, pal.bad),
        };
        bar(hdc, 184, y + 7, 176, 6, fill, color, pal.track);
        let meta_color = if lane.state == LaneState::Wait {
            pal.orange
        } else {
            pal.muted
        };
        text(
            hdc,
            &f_mono,
            meta_color,
            rect(366, y, W - 366 - PAD_X, 20),
            &lane.meta,
            co::DT::RIGHT | co::DT::VCENTER,
        );
    }

    // 상태 줄 한 줄(비면 빈 칸).
    if let Some(st) = &s.board.status {
        let c = match st.tone() {
            Tone::Warn => pal.orange,
            Tone::Ok => pal.ok,
            Tone::Bad => pal.bad,
        };
        bar(hdc, PAD_X, STATUS_Y + 2, 3, 18, 1.0, c, c);
        text(
            hdc,
            &f_body,
            pal.fg2,
            rect(PAD_X + 12, STATUS_Y, W - PAD_X * 2 - 12, 22),
            &text::status(st, lang),
            left | co::DT::END_ELLIPSIS,
        );
    }

    // 구분선과 아래 줄 왼쪽(단계·시간 또는 "복사했습니다").
    if let Ok(rule) = w::HBRUSH::CreateSolidBrush(pal.rule) {
        let _ = hdc.FillRect(rect(PAD_X, RULE_Y, W - PAD_X * 2, 1), &rule);
    }
    let copied = s.copied_until.is_some_and(|t| Instant::now() < t);
    let (foot, color) = if copied {
        (text::copied(lang).to_owned(), pal.ok)
    } else {
        (s.board.footer(s.started.elapsed()), pal.muted)
    };
    text(
        hdc,
        &f_mono,
        color,
        rect(PAD_X, FOOT_Y, 160, BTN_H),
        &foot,
        left,
    );

    // 버튼(끝났을 때만): 오른쪽부터 채운다. [닫기]는 진하게 칠한다.
    s.hits.clear();
    if s.board.finished {
        let mut right = gui::dpi_x(W - PAD_X);
        for a in s.board.actions.iter().rev() {
            let label = text::action(*a, lang);
            let tw = f_btn
                .as_ref()
                .and_then(|f| {
                    hdc.SelectObject(&**f)
                        .ok()
                        .map(|_g| hdc.GetTextExtentPoint32(label))
                })
                .and_then(|r| r.ok())
                .map_or(gui::dpi_x(60), |sz| sz.cx);
            let wd = tw + gui::dpi_x(BTN_PAD * 2);
            let rc = w::RECT {
                left: right - wd,
                top: gui::dpi_x(FOOT_Y),
                right,
                bottom: gui::dpi_x(FOOT_Y + BTN_H),
            };
            let primary = *a == Action::Close;
            let hover = s.hover == Some(*a);
            let (fill, line, fg) = if primary {
                (if hover { pal.fg2 } else { pal.done }, None, pal.bg)
            } else {
                (
                    if hover { pal.btn_hover } else { pal.btn },
                    Some(pal.btn_line),
                    pal.fg,
                )
            };
            round(hdc, rc, gui::dpi_x(6), fill, line);
            text(hdc, &f_btn, fg, rc, label, co::DT::CENTER | co::DT::VCENTER);
            s.hits.push((*a, rc));
            right = rc.left - gui::dpi_x(BTN_GAP);
        }
    }

    let _ = ps.BitBlt(
        w::POINT::default(),
        w::SIZE::with(client.right, client.bottom),
        hdc,
        w::POINT::default(),
        co::ROP::SRCCOPY,
    );
}
