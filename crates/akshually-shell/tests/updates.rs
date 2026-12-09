//! The shell's update check and install (ADR 0003), against a fake GitHub and a temp install:
//! what a launch or the daily check offers, and what installing does to the install.

#[path = "../../akshually/tests/support/fixtures.rs"]
mod fixtures;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;

use akshually::update::{Archive, Releases, Target, Updater};
use akshually_shell::Updates;
use fixtures::{FakeRelease, FakeReleases, TestDirs, tar_gz, write_executable};

/// A tag newer than any version akshually will be built as.
const NEWER: &str = "v99.0.0";
const TARGET: &str = "x86_64-unknown-linux-gnu";

fn newer_release() -> FakeReleases {
    let stem = format!("akshually-{NEWER}-{TARGET}");
    let archive = tar_gz(&stem, &[("akshually", "new binary")]);
    FakeReleases::new(vec![FakeRelease::new(NEWER).asset(&format!("{stem}.tar.gz"), archive)])
}

fn install() -> (TestDirs, PathBuf) {
    let dir = TestDirs::new();
    let exe = dir.path().join("akshually");
    write_executable(&exe, "old binary");
    (dir, exe)
}

fn updater(github: &FakeReleases, exe: PathBuf) -> Updater {
    Updater::new(Releases::new(&github.api()), exe).target(Target::new(TARGET, Archive::TarGz))
}

/// The shell's updates of the install `exe` from `github`, with `config` as the config file's text.
fn updates(github: &FakeReleases, exe: PathBuf, dir: &TestDirs, config: &str) -> Updates {
    let updater = updater(github, exe);
    fs::write(dir.config(), config).unwrap();
    Updates::new(updater, dir.config())
}

#[test]
fn a_newer_release_is_found() {
    let github = newer_release();
    let (dir, exe) = install();
    let updates = updates(&github, exe, &dir, "");

    let found = updates.check().unwrap();

    assert_eq!(found.map(|v| v.to_string()), Some("99.0.0".to_owned()));
}

#[test]
fn no_newer_release_finds_nothing() {
    let github = FakeReleases::new(vec![FakeRelease::new("v0.0.1")]);
    let (dir, exe) = install();
    let updates = updates(&github, exe, &dir, "");

    assert!(updates.check().unwrap().is_none());
}

#[test]
fn a_stable_install_is_not_offered_a_pre_release() {
    let github = FakeReleases::new(vec![FakeRelease::new("v99.0.0-rc.1")]);
    let (dir, exe) = install();
    // Whatever this build is: the branch is itself built as a pre-release before each release.
    let stable = updater(&github, exe).running_as("0.1.0".parse().unwrap());
    let updates = Updates::new(stable, dir.config());

    assert!(updates.check().unwrap().is_none());
}

#[test]
fn with_check_for_updates_off_nothing_is_looked_up() {
    let github = newer_release();
    let (dir, exe) = install();
    let updates = updates(&github, exe, &dir, "check_for_updates = false\n");

    let found = updates.check().unwrap();

    assert!(found.is_none());
    assert!(!github.looked_up(), "the releases were looked up");
}

#[test]
fn installing_replaces_the_install_with_the_release_found() {
    let github = newer_release();
    let (dir, exe) = install();
    let updates = updates(&github, exe.clone(), &dir, "");
    updates.check().unwrap();

    let installed = updates.install().unwrap();

    assert_eq!(installed.to_string(), "99.0.0");
    assert_eq!(fs::read_to_string(&exe).unwrap(), "new binary");
}

#[test]
fn installing_before_anything_was_found_says_so() {
    let github = newer_release();
    let (dir, exe) = install();
    let updates = updates(&github, exe.clone(), &dir, "");

    let error = updates.install().unwrap_err();

    assert!(error.to_string().contains("no newer Release"), "{error}");
    assert_eq!(fs::read_to_string(&exe).unwrap(), "old binary");
}

#[test]
fn an_install_that_cannot_be_written_says_so_and_points_to_the_install_script() {
    let github = newer_release();
    let (dir, exe) = install();
    let updates = updates(&github, exe.clone(), &dir, "");
    updates.check().unwrap();
    fs::set_permissions(dir.path(), fs::Permissions::from_mode(0o555)).unwrap();

    let error = updates.install().unwrap_err();

    fs::set_permissions(dir.path(), fs::Permissions::from_mode(0o755)).unwrap();
    let message = error.to_string();
    assert!(message.contains("can't write to") && message.contains("install.sh"), "{message}");
    assert_eq!(fs::read_to_string(&exe).unwrap(), "old binary");
}
