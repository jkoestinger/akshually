//! Fixtures for akshually's tests, shared by seam A (the core review service), seam B (the CLI
//! contract) and seam C (the Forge adapters, self-update). Nothing here knows about akshually
//! itself, so every seam can use it.

use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

use sha2::{Digest, Sha256};
use tempfile::TempDir;

/// A real, throwaway git repository on disk (the spec rules out git mocks). Git runs with no
/// global or system config, so tests are hermetic.
pub struct TestRepo {
    _dir: TempDir,
    path: PathBuf,
}

impl TestRepo {
    /// An empty repository whose default branch is `main`.
    pub fn new() -> Self {
        let dir = tempfile::Builder::new().prefix("akrepo").tempdir().expect("create repo dir");
        // Canonical, so it compares equal to what `git rev-parse --show-toplevel` reports
        // (macOS's /tmp is a symlink).
        let path = dir.path().canonicalize().expect("canonicalize repo dir");
        let repo = TestRepo { _dir: dir, path };
        repo.git(&["init", "--quiet", "--initial-branch=main"]);
        repo.git(&["config", "user.name", "Test"]);
        repo.git(&["config", "user.email", "test@example.com"]);
        repo.git(&["config", "commit.gpgsign", "false"]);
        repo
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Writes `contents` to `file` (relative to the repository root), creating directories.
    pub fn write(&self, file: &str, contents: &str) -> &Self {
        self.write_bytes(file, contents.as_bytes())
    }

    /// `write`, for contents that aren't text.
    pub fn write_bytes(&self, file: &str, contents: &[u8]) -> &Self {
        let path = self.path.join(file);
        fs::create_dir_all(path.parent().expect("a file in the repository has a parent dir"))
            .expect("create parent dirs");
        fs::write(path, contents).expect("write file");
        self
    }

    /// Deletes `file` (relative to the repository root) from the working tree.
    pub fn remove(&self, file: &str) -> &Self {
        fs::remove_file(self.path.join(file)).expect("remove file");
        self
    }

    /// Stages everything and commits it.
    pub fn commit_all(&self, message: &str) -> &Self {
        self.git(&["add", "--all"]);
        self.git(&["commit", "--quiet", "--allow-empty", "-m", message]);
        self
    }

    /// Creates `branch` at the current commit and switches to it.
    pub fn branch(&self, branch: &str) -> &Self {
        self.git(&["switch", "--quiet", "-c", branch]);
        self
    }

    /// Switches to the existing `branch`.
    pub fn switch(&self, branch: &str) -> &Self {
        self.git(&["switch", "--quiet", branch]);
        self
    }

    /// Adds a linked worktree of this repository on a new `branch`, created at the current
    /// commit. Keep `self` alive while the worktree is in use.
    pub fn worktree(&self, branch: &str) -> TestRepo {
        let dir = tempfile::Builder::new().prefix("akwt").tempdir().expect("create worktree dir");
        let path = dir.path().canonicalize().expect("canonicalize worktree dir");
        self.git(&["worktree", "add", "--quiet", "-b", branch, path.to_str().expect("UTF-8 temp path")]);
        TestRepo { _dir: dir, path }
    }

    /// Runs git in the repository and returns its trimmed stdout, panicking on failure.
    pub fn git(&self, args: &[&str]) -> String {
        let out = Command::new("git")
            .args(args)
            .current_dir(&self.path)
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .output()
            .expect("run git");
        assert!(out.status.success(), "git {args:?} failed: {}", String::from_utf8_lossy(&out.stderr));
        String::from_utf8(out.stdout).expect("git output is UTF-8").trim().to_owned()
    }
}

impl Default for TestRepo {
    fn default() -> Self {
        Self::new()
    }
}

/// A short temporary directory under `/tmp` holding akshually's state and runtime dirs. Short,
/// because a Unix socket path must fit in 104 bytes on macOS, where `$TMPDIR` is long.
pub struct TestDirs {
    root: TempDir,
}

impl TestDirs {
    pub fn new() -> Self {
        let root = tempfile::Builder::new().prefix("ak").tempdir_in("/tmp").expect("create temp dir");
        TestDirs { root }
    }

    pub fn path(&self) -> &Path {
        self.root.path()
    }

    /// akshually's state dir (`AKSHUALLY_STATE_DIR`), not created up front.
    pub fn state(&self) -> PathBuf {
        self.root.path().join("state")
    }

    /// akshually's runtime dir (`AKSHUALLY_RUNTIME_DIR`), holding the socket; not created up front.
    pub fn runtime(&self) -> PathBuf {
        self.root.path().join("run")
    }

    /// The config file to pass as `AKSHUALLY_CONFIG`, so akshually never reads the user's own.
    /// Not created: akshually uses its defaults when there is no such file.
    pub fn config(&self) -> PathBuf {
        self.root.path().join("config.toml")
    }
}

impl Default for TestDirs {
    fn default() -> Self {
        Self::new()
    }
}

/// Polls `check` until it returns `Some`, panicking with `what` after `timeout`.
pub fn wait_until<T>(timeout: Duration, what: &str, mut check: impl FnMut() -> Option<T>) -> T {
    let deadline = Instant::now() + timeout;
    loop {
        if let Some(value) = check() {
            return value;
        }
        assert!(Instant::now() < deadline, "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(10));
    }
}

/// `sh -c script` with `dir` as its first argument: a stand-in for a program that a test lets
/// behave as the script says.
pub fn sh_script(script: &str, dir: &Path) -> Command {
    let mut command = Command::new("sh");
    command.args(["-c", script, "script"]).arg(dir);
    command
}

/// How long a file has to appear: whatever writes it is a script that starts at once.
const FILE_TIMEOUT: Duration = Duration::from_secs(10);

/// Waits until the file at `path` has some text in it, and returns the text.
pub fn wait_for_file(path: &Path) -> String {
    wait_until(FILE_TIMEOUT, &format!("{} to appear", path.display()), || {
        fs::read_to_string(path).ok().filter(|text| !text.is_empty())
    })
}

/// How long a fake CLI may stay unrunnable after it is written.
const FAKE_CLI_TIMEOUT: Duration = Duration::from_secs(5);

/// Writes a fake CLI (`gh`, `glab`) at `path`: an executable `sh` script running `body`, ready to
/// run when this returns.
pub fn fake_cli(path: &Path, body: &str) -> PathBuf {
    use std::os::unix::fs::PermissionsExt;
    fs::write(path, format!("#!/bin/sh\n[ \"$1\" = --probe ] && exit 0\n{body}")).expect("write the fake CLI");
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("make the fake CLI executable");
    // A child forked by another test thread while the script was open for writing keeps it
    // "busy" (ETXTBSY, 26) until that child execs; wait for it to be runnable.
    wait_until(FAKE_CLI_TIMEOUT, "the fake CLI to be runnable", || match Command::new(path).arg("--probe").status() {
        Ok(_) => Some(()),
        Err(e) if e.raw_os_error() == Some(26) => None,
        Err(e) => panic!("can't run the fake CLI {}: {e}", path.display()),
    });
    path.to_owned()
}

/// A local HTTP server answering each request on its own thread with `answer(path_and_query)`,
/// for what a mock server answering one request at a time can't show: requests made at the
/// same time. Returns its base URL.
pub fn threaded_http_server(answer: impl Fn(&str) -> String + Send + Sync + 'static) -> String {
    use std::io::{BufRead, BufReader, Write};
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind a local port");
    let url = format!("http://{}", listener.local_addr().expect("the bound address"));
    let answer = std::sync::Arc::new(answer);
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let (Ok(stream), answer) = (stream, answer.clone()) else { continue };
            std::thread::spawn(move || {
                let mut reader = BufReader::new(stream.try_clone().expect("clone the connection"));
                // One request after another on a kept-alive connection; none has a body.
                loop {
                    let mut request = String::new();
                    if reader.read_line(&mut request).unwrap_or(0) == 0 {
                        return;
                    }
                    let mut header = String::new();
                    while reader.read_line(&mut header).is_ok_and(|n| n > 2) {
                        header.clear();
                    }
                    let target = request.split(' ').nth(1).unwrap_or("/").to_owned();
                    let body = answer(&target);
                    let response = format!("HTTP/1.1 200 OK\r\ncontent-length: {}\r\n\r\n{body}", body.len());
                    if (&stream).write_all(response.as_bytes()).is_err() {
                        return;
                    }
                }
            });
        }
    });
    url
}

/// A release a [`FakeReleases`] serves: its tag and its assets, with a `SHA256SUMS` listing them.
pub struct FakeRelease {
    tag: String,
    assets: Vec<(String, Vec<u8>)>,
    /// The hash `SHA256SUMS` lists for an asset instead of its own, by name.
    wrong_hashes: Vec<String>,
}

impl FakeRelease {
    pub fn new(tag: &str) -> Self {
        FakeRelease { tag: tag.to_owned(), assets: Vec::new(), wrong_hashes: Vec::new() }
    }

    /// Attaches the asset `name` holding `contents`.
    pub fn asset(mut self, name: &str, contents: Vec<u8>) -> Self {
        self.assets.push((name.to_owned(), contents));
        self
    }

    /// Lists a hash in `SHA256SUMS` for the asset `name` that isn't its own.
    pub fn wrong_hash_for(mut self, name: &str) -> Self {
        self.wrong_hashes.push(name.to_owned());
        self
    }
}

/// A fake GitHub REST API for one repository, serving its releases list and each release's
/// assets (`SHA256SUMS` included) from a local `mockito` server.
pub struct FakeReleases {
    server: mockito::ServerGuard,
    /// The releases list's mock, which counts the lookups.
    list: mockito::Mock,
}

impl FakeReleases {
    /// Serves `releases`, listed in the order given (GitHub lists the newest first).
    pub fn new(releases: Vec<FakeRelease>) -> Self {
        let mut server = mockito::Server::new();
        let url = server.url();
        let mut listed = Vec::new();
        for release in releases {
            let mut sums = String::new();
            let mut assets = Vec::new();
            for (name, contents) in &release.assets {
                let hash = if release.wrong_hashes.contains(name) { "f".repeat(64) } else { sha256_hex(contents) };
                sums.push_str(&format!("{hash}  {name}\n"));
                assets.push((name.clone(), contents.clone()));
            }
            assets.push(("SHA256SUMS".to_owned(), sums.into_bytes()));
            let mut listed_assets = Vec::new();
            for (name, contents) in assets {
                let path = format!("/download/{}/{name}", release.tag);
                server.mock("GET", path.as_str()).with_body(contents).create();
                listed_assets.push(serde_json::json!({ "name": name, "browser_download_url": format!("{url}{path}") }));
            }
            listed.push(serde_json::json!({ "tag_name": release.tag, "draft": false, "assets": listed_assets }));
        }
        let list = server
            .mock("GET", "/releases")
            .match_query(mockito::Matcher::Any)
            .with_body(serde_json::Value::Array(listed).to_string())
            // So `matched` says whether anything looked the releases up.
            .expect_at_least(1)
            .create();
        FakeReleases { server, list }
    }

    /// The fake repository's REST API base, to pass as `AKSHUALLY_RELEASES_API`.
    pub fn api(&self) -> String {
        self.server.url()
    }

    /// Whether anything asked for the releases list.
    pub fn looked_up(&self) -> bool {
        self.list.matched()
    }
}

/// The SHA-256 of `bytes`, in lower-case hex, as `sha256sum` prints it.
pub fn sha256_hex(bytes: &[u8]) -> String {
    Sha256::digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
}

/// A `.tar.gz` of the directory `root` holding `files` (paths relative to it, and contents),
/// as `tar` packs it.
pub fn tar_gz(root: &str, files: &[(&str, &str)]) -> Vec<u8> {
    pack(root, files, |dir, archive| {
        archiver(Command::new("tar").arg("-C").arg(dir).arg("-czf").arg(archive).arg(root));
    })
}

/// A `.zip` of the directory `root` holding `files` (paths relative to it, and contents), as
/// `zip` packs it.
pub fn zip(root: &str, files: &[(&str, &str)]) -> Vec<u8> {
    pack(root, files, |dir, archive| {
        archiver(Command::new("zip").arg("-qry").arg(archive).arg(root).current_dir(dir));
    })
}

/// Writes `files` under `root` in a scratch dir, then has `archive_to` pack `root` from it.
fn pack(root: &str, files: &[(&str, &str)], archive_to: impl FnOnce(&Path, &Path)) -> Vec<u8> {
    let dir = TestDirs::new();
    for (path, contents) in files {
        let path = dir.path().join(root).join(path);
        fs::create_dir_all(path.parent().expect("a file has a parent dir")).expect("create parent dirs");
        fs::write(path, contents).expect("write a file to pack");
    }
    // With an extension, so `zip` doesn't add `.zip` to it.
    let archive = dir.path().join("packed.archive");
    archive_to(dir.path(), &archive);
    fs::read(&archive).expect("read the packed archive")
}

/// Writes an executable file holding `contents` at `path`.
pub fn write_executable(path: &Path, contents: &str) {
    use std::os::unix::fs::PermissionsExt;
    fs::write(path, contents).expect("write the executable");
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("make it executable");
}

fn archiver(cmd: &mut Command) {
    let out = cmd.output().expect("run the archiver");
    assert!(out.status.success(), "{cmd:?} failed: {}", String::from_utf8_lossy(&out.stderr));
}
