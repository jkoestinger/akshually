//! Unpacking the backend that is embedded in the binary: where it goes, that a rebuilt binary
//! never runs an older copy, and that copies of other versions are cleaned up (ADR 0005).

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::process::Command;
use std::time::{Duration, SystemTime};

use akshually::payload::unpack;

/// A payload as `packaging/payload.sh` makes it: a `release/` directory and `akshually-shell`,
/// both holding `marker`.
fn payload(marker: &str) -> Vec<u8> {
    let dir = tempfile::tempdir().unwrap();
    fs::create_dir_all(dir.path().join("release/bin")).unwrap();
    fs::write(dir.path().join("release/bin/akshually"), marker).unwrap();
    fs::write(dir.path().join("akshually-shell"), marker).unwrap();
    for file in ["release/bin/akshually", "akshually-shell"] {
        fs::set_permissions(dir.path().join(file), fs::Permissions::from_mode(0o755)).unwrap();
    }
    let archive = dir.path().join("payload.tar.gz");
    let status = Command::new("tar")
        .arg("-czf")
        .arg(&archive)
        .arg("-C")
        .arg(dir.path())
        .args(["release", "akshually-shell"])
        .status()
        .unwrap();
    assert!(status.success());
    fs::read(archive).unwrap()
}

fn entries(dir: &Path) -> Vec<String> {
    let mut names: Vec<_> = fs::read_dir(dir).unwrap().map(|e| e.unwrap().file_name().into_string().unwrap()).collect();
    names.sort();
    names
}

#[test]
fn unpacks_the_release_and_the_shell_under_the_key() {
    let root = tempfile::tempdir().unwrap();

    let unpacked = unpack(&payload("one"), "key1", root.path()).unwrap();

    assert_eq!(unpacked.dir(), root.path().join("key1"));
    assert_eq!(fs::read_to_string(unpacked.release().join("bin/akshually")).unwrap(), "one");
    assert_eq!(fs::read_to_string(unpacked.shell()).unwrap(), "one");
    let mode = fs::metadata(unpacked.shell()).unwrap().permissions().mode();
    assert_eq!(mode & 0o111, 0o111, "the shell isn't executable");
}

#[test]
fn creates_the_root_private_to_the_user() {
    let parent = tempfile::tempdir().unwrap();
    let root = parent.path().join("backend");

    unpack(&payload("one"), "key1", &root).unwrap();

    assert_eq!(fs::metadata(&root).unwrap().permissions().mode() & 0o777, 0o700);
}

#[test]
fn a_second_unpack_under_the_same_key_leaves_the_copy_alone() {
    let root = tempfile::tempdir().unwrap();
    let first = unpack(&payload("one"), "key1", root.path()).unwrap();
    fs::write(first.dir().join("seen"), "").unwrap();

    unpack(&payload("one"), "key1", root.path()).unwrap();

    assert!(first.dir().join("seen").exists(), "unpacked again");
}

#[test]
fn a_rebuilt_binary_runs_its_own_backend_and_removes_the_older_one() {
    let root = tempfile::tempdir().unwrap();
    unpack(&payload("old"), "old-key", root.path()).unwrap();

    let unpacked = unpack(&payload("new"), "new-key", root.path()).unwrap();

    assert_eq!(fs::read_to_string(unpacked.release().join("bin/akshually")).unwrap(), "new");
    assert_eq!(entries(root.path()), ["new-key"]);
}

#[test]
fn removes_a_crashed_unpack_but_not_one_in_progress() {
    let root = tempfile::tempdir().unwrap();
    let stale = root.path().join(".unpack-stale");
    let fresh = root.path().join(".unpack-fresh");
    fs::create_dir_all(&stale).unwrap();
    fs::create_dir_all(&fresh).unwrap();
    let two_days_ago = SystemTime::now() - Duration::from_secs(2 * 24 * 3600);
    fs::File::open(&stale).unwrap().set_modified(two_days_ago).unwrap();

    unpack(&payload("one"), "key1", root.path()).unwrap();

    assert_eq!(entries(root.path()), [".unpack-fresh", "key1"]);
}

// `in_use` reads /proc, and the embedded payload is only built for the Linux release.
#[cfg(target_os = "linux")]
#[test]
fn keeps_the_copy_of_another_version_while_a_process_runs_from_it() {
    let root = tempfile::tempdir().unwrap();
    let old = unpack(&payload("old"), "old-key", root.path()).unwrap();
    // The old backend, still shutting down after a Restart: a program running from its directory.
    let running = old.release().join("bin/running");
    fs::copy("/bin/sleep", &running).unwrap();
    let mut backend = spawn_once_runnable(&running);

    unpack(&payload("new"), "new-key", root.path()).unwrap();
    let kept = entries(root.path());
    backend.kill().unwrap();
    backend.wait().unwrap();
    unpack(&payload("new"), "new-key", root.path()).unwrap();

    assert_eq!(kept, ["new-key", "old-key"], "removed a copy that is in use");
    assert_eq!(entries(root.path()), ["new-key"], "kept the copy once nothing ran from it");
}

// `in_use` reads /proc, and the embedded payload is only built for the Linux release.
#[cfg(target_os = "linux")]
#[test]
fn keeps_a_copy_in_use_when_the_state_directory_is_behind_a_symlink() {
    let real = tempfile::tempdir().unwrap();
    let linked = tempfile::tempdir().unwrap();
    let root = linked.path().join("backend");
    std::os::unix::fs::symlink(real.path(), &root).unwrap();
    let old = unpack(&payload("old"), "old-key", &root).unwrap();
    let running = old.release().join("bin/running");
    fs::copy("/bin/sleep", &running).unwrap();
    let mut backend = spawn_once_runnable(&running);

    unpack(&payload("new"), "new-key", &root).unwrap();
    let kept = entries(&root);
    backend.kill().unwrap();
    backend.wait().unwrap();

    assert_eq!(kept, ["new-key", "old-key"], "removed a copy that is in use");
}

#[test]
fn says_what_failed_when_the_payload_is_not_an_archive() {
    let root = tempfile::tempdir().unwrap();

    let error = unpack(b"not an archive", "key1", root.path()).unwrap_err();

    assert!(error.to_string().contains("can't unpack the akshually backend"), "{error}");
    assert_eq!(entries(root.path()), Vec::<String>::new(), "left a half-unpacked copy");
}

/// A payload of many files stamped in the far future, as one built on a machine whose clock is
/// ahead of the user's: GNU tar warns about every one of them.
fn payload_from_the_future(files: usize) -> Vec<u8> {
    let dir = tempfile::tempdir().unwrap();
    fs::create_dir_all(dir.path().join("release/lib")).unwrap();
    // Incompressible, so that the archive is far bigger than a pipe and tar warns while the
    // payload is still being written to it.
    let mut noise = vec![0u8; 2_000_000];
    std::io::Read::read_exact(&mut fs::File::open("/dev/urandom").unwrap(), &mut noise).unwrap();
    fs::write(dir.path().join("akshually-shell"), noise).unwrap();
    // Stamped here, not with tar's `--mtime`, which macOS's bsdtar rejects.
    let future = SystemTime::now() + Duration::from_secs(900 * 365 * 24 * 3600);
    for n in 0..files {
        let file = dir.path().join(format!("release/lib/a-rather-long-file-name-to-fill-the-pipe-{n}.beam"));
        fs::write(&file, "x").unwrap();
        fs::File::open(&file).unwrap().set_modified(future).unwrap();
    }
    let archive = dir.path().join("payload.tar.gz");
    let status = Command::new("tar")
        .arg("-czf")
        .arg(&archive)
        .arg("-C")
        .arg(dir.path())
        .args(["release", "akshually-shell"])
        .status()
        .unwrap();
    assert!(status.success());
    fs::read(archive).unwrap()
}

#[test]
fn unpacking_files_stamped_in_the_future_does_not_hang() {
    let root = tempfile::tempdir().unwrap();
    let payload = payload_from_the_future(2500);
    let path = root.path().to_owned();
    let (done, finished) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let _ = done.send(unpack(&payload, "key1", &path).map(|u| u.dir().to_owned()));
    });

    let result = finished.recv_timeout(Duration::from_secs(20)).expect("unpacking hung on tar's warnings");

    assert_eq!(result.unwrap(), root.path().join("key1"));
}

/// How long a copied program may stay unrunnable.
#[cfg(target_os = "linux")]
const RUNNABLE_TIMEOUT: Duration = Duration::from_secs(5);

/// Runs the copy of `sleep` at `program`. A child forked by another test thread while the copy was
/// open for writing keeps it "busy" (ETXTBSY, 26) until that child execs, so the spawn is tried again.
#[cfg(target_os = "linux")]
fn spawn_once_runnable(program: &Path) -> std::process::Child {
    let deadline = std::time::Instant::now() + RUNNABLE_TIMEOUT;
    loop {
        match Command::new(program).arg("60").spawn() {
            Ok(child) => return child,
            Err(e) if e.raw_os_error() == Some(26) && std::time::Instant::now() < deadline => std::thread::yield_now(),
            Err(e) => panic!("can't run {}: {e}", program.display()),
        }
    }
}
