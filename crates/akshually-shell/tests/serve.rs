//! What the shell does when the backend asks (notify, install, restart) and what it tells the
//! backend about updates, against a fake backend on a real socket, a fake desktop and a fake GitHub.

mod support;

use std::fs;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use akshually_core::Paths;
use akshually_core::update::{Archive, Releases, Target, Updater};
use akshually_shell::{Desktop, Updates, check_and_report, serve};
use akshually_testkit::{FakeRelease, FakeReleases, TestDirs, tar_gz, wait_until, write_executable};
use serde_json::json;
use support::FakeBackend;

const NEWER: &str = "v99.0.0";
const TARGET: &str = "x86_64-unknown-linux-gnu";
const TOKEN: &str = "launch-token";

/// A desktop that records what the shell asked of it.
#[derive(Default)]
struct FakeDesktop {
    focused: AtomicBool,
    notifications: Mutex<Vec<(String, String)>>,
    restarts: AtomicUsize,
    raised: Mutex<Vec<Option<String>>>,
}

impl Desktop for FakeDesktop {
    fn focused(&self) -> bool {
        self.focused.load(Ordering::SeqCst)
    }
    fn notify(&self, title: &str, body: &str) {
        self.notifications.lock().unwrap().push((title.to_owned(), body.to_owned()));
    }
    fn restart(&self) {
        self.restarts.fetch_add(1, Ordering::SeqCst);
    }
    fn show(&self, activation_token: Option<&str>) {
        self.raised.lock().unwrap().push(activation_token.map(str::to_owned));
    }
}

struct World {
    dirs: TestDirs,
    paths: Paths,
    backend: FakeBackend,
    desktop: Arc<FakeDesktop>,
    updates: Arc<Updates>,
    exe: PathBuf,
    _github: FakeReleases,
}

/// A shell attached to a fake backend, updating an install from a fake GitHub that has `NEWER`.
fn world() -> World {
    let dirs = TestDirs::new();
    let paths = Paths::new(dirs.state(), dirs.runtime());
    let backend = FakeBackend::serve(&paths);
    let desktop = Arc::new(FakeDesktop::default());
    let exe = dirs.path().join("akshually");
    write_executable(&exe, "old binary");
    let stem = format!("akshually-{NEWER}-{TARGET}");
    let archive = tar_gz(&stem, &[("akshually", "new binary")]);
    let github = FakeReleases::new(vec![FakeRelease::new(NEWER).asset(&format!("{stem}.tar.gz"), archive)]);
    let updater = Updater::new(Releases::new(&github.api()), exe.clone()).target(Target::new(TARGET, Archive::TarGz));
    let updates = Arc::new(Updates::new(updater, dirs.config()));
    let shell = (paths.clone(), updates.clone(), desktop.clone());
    std::thread::spawn(move || {
        let _ = serve(&shell.0, TOKEN, shell.1, shell.2);
    });
    World { dirs, paths, backend, desktop, updates, exe, _github: github }
}

fn notified(world: &World) -> Vec<(String, String)> {
    world.desktop.notifications.lock().unwrap().clone()
}

#[test]
fn the_shell_attaches_with_the_token_of_its_launch() {
    let world = world();

    let attach = world.backend.report("shell");

    assert_eq!(attach["v"], 3);
    assert_eq!(attach["token"], TOKEN);
}

#[test]
fn a_notification_is_shown_naming_the_session_while_the_window_is_unfocused() {
    let world = world();
    world.desktop.focused.store(false, Ordering::SeqCst);

    world.backend.ask(&json!({
        "v": 3, "event": "notify", "session": "s1", "title": "Your Turn to review", "body": "repo (main)"
    }));

    wait_until(Duration::from_secs(10), "the notification", || (!notified(&world).is_empty()).then_some(()));
    assert_eq!(notified(&world), [("Your Turn to review".to_owned(), "repo (main)".to_owned())]);
}

#[test]
fn no_notification_is_shown_while_the_window_is_focused() {
    let world = world();
    world.desktop.focused.store(true, Ordering::SeqCst);
    world.backend.ask(&json!({"v": 3, "event": "notify", "session": "s1", "title": "A", "body": "B"}));
    // The next request is handled after the first: seeing its effect means the first was dealt with.
    world.backend.ask(&json!({"v": 3, "event": "restart"}));

    wait_until(Duration::from_secs(10), "the restart", || {
        (world.desktop.restarts.load(Ordering::SeqCst) > 0).then_some(())
    });

    assert!(notified(&world).is_empty());
}

#[test]
fn a_show_request_raises_the_window_with_the_launchs_activation_token() {
    let world = world();

    world.backend.ask(&json!({"v": 3, "event": "show", "activation_token": "token-1"}));
    world.backend.ask(&json!({"v": 3, "event": "show", "activation_token": null}));

    wait_until(Duration::from_secs(10), "the Window to be raised twice", || {
        (world.desktop.raised.lock().unwrap().len() == 2).then_some(())
    });
    assert_eq!(*world.desktop.raised.lock().unwrap(), [Some("token-1".to_owned()), None]);
}

#[test]
fn checking_tells_the_backend_about_a_newer_release() {
    let world = world();

    check_and_report(&world.paths, &world.updates);

    assert_eq!(world.backend.report("update_available")["version"], "99.0.0");
}

#[test]
fn checking_with_check_for_updates_off_tells_the_backend_nothing() {
    let world = world();
    fs::write(world.dirs.config(), "check_for_updates = false\n").unwrap();

    check_and_report(&world.paths, &world.updates);

    assert!(!world.backend.got("update_available"));
}

#[test]
fn an_install_request_installs_the_release_found_and_tells_the_backend() {
    let world = world();
    check_and_report(&world.paths, &world.updates);

    world.backend.ask(&json!({"v": 3, "event": "install"}));

    assert_eq!(world.backend.report("update_installed")["version"], "99.0.0");
    assert_eq!(fs::read_to_string(&world.exe).unwrap(), "new binary");
}

#[test]
fn an_install_that_fails_tells_the_backend_why() {
    let world = world();
    // Nothing was found yet, so there is nothing to install.

    world.backend.ask(&json!({"v": 3, "event": "install"}));

    let failed = world.backend.report("update_failed");
    assert!(failed["message"].as_str().unwrap().contains("no newer release"), "{failed}");
    assert_eq!(fs::read_to_string(&world.exe).unwrap(), "old binary");
}

#[test]
fn a_restart_request_restarts_the_app() {
    let world = world();

    world.backend.ask(&json!({"v": 3, "event": "restart"}));

    wait_until(Duration::from_secs(10), "the restart", || {
        (world.desktop.restarts.load(Ordering::SeqCst) == 1).then_some(())
    });
}
