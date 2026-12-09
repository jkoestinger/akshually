//! The CLI contract the Rust side owns, against a fake app: the request each command and flag
//! sends, what the CLI does with each kind of reply, the hints and exit codes. What the app does
//! with a request is the backend's (`backend/test/e2e/cli_test.exs` runs this binary against it).

mod support;

use std::path::PathBuf;
use std::process::Output;

use serde_json::{Value, json};

use support::fixtures::TestDirs;
use support::{Answer, FakeApp, PROTOCOL, finish_with_stdin, stderr_of, stdout_of};

const EXIT_ERROR: i32 = 1;
const EXIT_USAGE: i32 = 2;
const PR_URL: &str = "https://forge.test/acme/web/pull/7";

/// A directory to run the CLI in, whose path is what the CLI reads back as its `cwd`.
fn working_dir() -> (TestDirs, PathBuf) {
    let dir = TestDirs::new();
    let cwd = dir.path().canonicalize().expect("canonicalize the working dir");
    (dir, cwd)
}

fn approved() -> Answer {
    Answer::Ok(json!({ "outcome": "approved" }))
}

/// The request line the CLI sends for `op`, with the protocol version, plus `fields`.
fn request(op: &str, fields: Value) -> Value {
    let mut request = json!({ "v": PROTOCOL, "op": op });
    request.as_object_mut().unwrap().extend(fields.as_object().unwrap().clone());
    request
}

#[test]
fn start_sends_the_working_directory_and_says_the_session_base_is_recorded() {
    let app = FakeApp::start();
    let (_dir, cwd) = working_dir();

    let out = app.run(&cwd, &["start"]);

    assert_eq!(
        stdout_of(&out),
        "Session base recorded: `akshually review` will show only the changes made from now on.\n"
    );
    assert_eq!(app.only_request(), request("start", json!({ "cwd": cwd })));
}

#[test]
fn review_sends_the_working_directory_and_no_options_by_default() {
    let app = FakeApp::answering(vec![("review", approved())]);
    let (_dir, cwd) = working_dir();

    let out = app.run(&cwd, &["review"]);

    assert_eq!(stdout_of(&out), "Approved.\n");
    app.wait_for_connections(1);
    assert_eq!(app.requests(), [request("review", json!({ "cwd": cwd })), request("ack", json!({}))]);
}

#[test]
fn review_sends_its_options_when_the_agent_gave_them() {
    let cases: [(&[&str], Value); 5] = [
        (&["--base", "topic"], json!({ "base": "topic" })),
        (&["--untracked"], json!({ "untracked": true })),
        (&["--no-untracked"], json!({ "untracked": false })),
        (&["--base", "topic", "--no-untracked"], json!({ "base": "topic", "untracked": false })),
        (&["main..topic"], json!({ "range": "main..topic" })),
    ];
    for (args, options) in cases {
        let app = FakeApp::answering(vec![("review", approved())]);
        let (_dir, cwd) = working_dir();

        stdout_of(&app.run(&cwd, &[&["review"], args].concat()));

        app.wait_for_connections(1);
        let mut expected = json!({ "cwd": cwd });
        expected.as_object_mut().unwrap().extend(options.as_object().unwrap().clone());
        assert_eq!(app.requests()[0], request("review", expected), "{args:?}");
    }
}

#[test]
fn review_refuses_a_base_together_with_a_range_and_sends_nothing() {
    let app = FakeApp::start();
    let (_dir, cwd) = working_dir();

    let out = app.run(&cwd, &["review", "--base", "main", "main..topic"]);

    assert_eq!(out.status.code(), Some(EXIT_USAGE));
    assert!(app.requests().is_empty(), "a refused review reached the app");
}

#[test]
fn review_pr_asks_for_the_pull_request_and_takes_no_local_options() {
    let app = FakeApp::answering(vec![("review", approved())]);
    let (_dir, cwd) = working_dir();

    stdout_of(&app.run(&cwd, &["review", "--pr", PR_URL]));

    app.wait_for_connections(1);
    assert_eq!(app.requests()[0], request("review", json!({ "cwd": "", "pr": PR_URL })));
    let refused = app.run(&cwd, &["review", "--pr", PR_URL, "--base", "main"]);
    assert_eq!(refused.status.code(), Some(EXIT_USAGE));
}

/// What `akshually draft args` sends, and prints.
fn drafted(args: &[&str]) -> (Value, String) {
    let app = FakeApp::start();
    let (_dir, cwd) = working_dir();
    let out = app.run(&cwd, &[&["draft"], args].concat());
    let mut sent = app.only_request();
    assert_eq!(sent["cwd"], json!(cwd));
    sent["cwd"] = json!("cwd");
    (sent, stdout_of(&out))
}

#[test]
fn draft_sends_each_kind_of_anchor_and_prints_the_thread() {
    let lines = json!({ "kind": "lines", "path": "src/lib.rs", "side": "new", "start": 2, "end": 3 });
    let cases: [(&[&str], Value); 5] = [
        (&["--lines", "src/lib.rs:2-3", "Name it."], lines),
        (
            &["--lines", "src/lib.rs:2", "Name it."],
            json!({ "kind": "lines", "path": "src/lib.rs", "side": "new", "start": 2, "end": 2 }),
        ),
        (
            &["--lines", "src/lib.rs:1-2", "--old", "Name it."],
            json!({ "kind": "lines", "path": "src/lib.rs", "side": "old", "start": 1, "end": 2 }),
        ),
        (&["--file", "src/lib.rs", "Name it."], json!({ "kind": "file", "path": "src/lib.rs" })),
        (&["--review", "Name it."], json!({ "kind": "review" })),
    ];
    for (args, anchor) in cases {
        let (sent, printed) = drafted(args);

        assert_eq!(sent, request("draft", json!({ "cwd": "cwd", "anchor": anchor, "body": "Name it." })), "{args:?}");
        assert_eq!(printed, "T1\n", "{args:?}");
    }
}

#[test]
fn draft_takes_a_suggestion_fence_out_of_the_body() {
    let (sent, _) = drafted(&["--lines", "src/lib.rs:2", "Name it.\n\n```suggestion\n    okta();\n```\n"]);

    assert_eq!(sent["body"], "Name it.");
    assert_eq!(sent["suggestion"], "    okta();\n");
}

#[test]
fn draft_with_pr_names_the_pull_request() {
    let (sent, _) = drafted(&["--pr", PR_URL, "--file", "README.md", "Link the docs."]);

    assert_eq!(sent["pr"], PR_URL);
    assert_eq!(sent["anchor"], json!({ "kind": "file", "path": "README.md" }));
}

#[test]
fn draft_without_an_anchor_is_a_usage_error() {
    let app = FakeApp::start();
    let (_dir, cwd) = working_dir();

    let out = app.run(&cwd, &["draft", "Name it."]);

    assert_eq!(out.status.code(), Some(EXIT_USAGE));
    assert!(app.requests().is_empty());
}

#[test]
fn draft_and_reply_read_their_body_from_stdin_when_given_a_dash() {
    let app = FakeApp::start();
    let (_dir, cwd) = working_dir();
    let body = "Line one.\n\nLine `two`.\n";

    stdout_of(&finish_with_stdin(app.akshually(&cwd, &["draft", "--review", "-"]), body.as_bytes()));
    stdout_of(&finish_with_stdin(app.akshually(&cwd, &["reply", "T1", "-"]), body.as_bytes()));

    let sent: Vec<Value> = app.requests().iter().map(|r| r["body"].clone()).collect();
    assert_eq!(sent, [body, body]);
}

#[test]
fn a_body_that_cannot_be_read_from_stdin_exits_1_before_asking_the_app() {
    let app = FakeApp::start();
    let (_dir, cwd) = working_dir();

    let out = finish_with_stdin(app.akshually(&cwd, &["reply", "T1", "-"]), b"not UTF-8: \xff\n");

    assert_eq!(out.status.code(), Some(EXIT_ERROR));
    assert!(stderr_of(&out).starts_with("akshually: can't read the Comment from stdin"), "{}", stderr_of(&out));
    assert!(app.requests().is_empty());
}

#[test]
fn reply_and_resolve_send_the_thread_and_return_at_once() {
    let app = FakeApp::start();
    let (_dir, cwd) = working_dir();

    let replied = app.run(&cwd, &["reply", "T1", "Dropped it."]);
    let resolved = app.run(&cwd, &["resolve", "T1"]);

    assert_eq!((stdout_of(&replied), stdout_of(&resolved)), (String::new(), String::new()));
    assert_eq!(
        app.requests(),
        [
            request("reply", json!({ "cwd": cwd, "thread": "T1", "body": "Dropped it." })),
            request("resolve", json!({ "cwd": cwd, "thread": "T1" })),
        ]
    );
}

#[test]
fn reply_and_resolve_with_pr_name_the_pull_request() {
    let app = FakeApp::start();
    let (_dir, cwd) = working_dir();

    stdout_of(&app.run(&cwd, &["reply", "--pr", PR_URL, "T1", "Done."]));
    stdout_of(&app.run(&cwd, &["resolve", "--pr", PR_URL, "T1"]));

    assert_eq!(
        app.requests(),
        [
            request("reply", json!({ "cwd": cwd, "pr": PR_URL, "thread": "T1", "body": "Done." })),
            request("resolve", json!({ "cwd": cwd, "pr": PR_URL, "thread": "T1" })),
        ]
    );
}

/// What `akshually args` prints on stderr when the app answers every request with an error.
fn refused(code: &'static str, message: &'static str, args: &[&str]) -> Output {
    let app = FakeApp::answering(
        ["start", "review", "reply", "resolve", "draft"].map(|op| (op, Answer::Err(code, message))).into(),
    );
    let (_dir, cwd) = working_dir();
    app.run(&cwd, args)
}

fn error_line(out: &Output) -> String {
    assert_eq!(out.status.code(), Some(EXIT_ERROR), "stderr: {}", stderr_of(out));
    assert!(out.stdout.is_empty(), "stdout: {}", String::from_utf8_lossy(&out.stdout));
    stderr_of(out)
}

#[test]
fn a_call_with_no_session_says_what_to_run_first() {
    let message = "no Session on branch agent";
    let local = refused("no_session", message, &["reply", "T1", "Done."]);
    let pr = refused("no_session", message, &["resolve", "--pr", PR_URL, "T1"]);

    assert_eq!(error_line(&local), "akshually: no Session on branch agent; run `akshually review` first\n");
    assert_eq!(
        error_line(&pr),
        format!("akshually: no Session on branch agent; run `akshually review --pr {PR_URL}` first\n")
    );
}

#[test]
fn a_call_on_an_ended_session_says_the_next_review_collects_its_outcome_but_review_itself_adds_nothing() {
    let message = "this Session has ended";
    let draft = refused("ended", message, &["draft", "--file", "lib.rs", "Split this."]);
    let draft_pr = refused("ended", message, &["draft", "--pr", PR_URL, "--review", "Hm."]);
    let review = refused("ended", message, &["review"]);

    assert_eq!(
        error_line(&draft),
        "akshually: this Session has ended; your next `akshually review` collects its outcome\n"
    );
    assert_eq!(
        error_line(&draft_pr),
        format!("akshually: this Session has ended; your next `akshually review --pr {PR_URL}` collects its outcome\n")
    );
    assert_eq!(error_line(&review), "akshually: this Session has ended\n");
}

#[test]
fn every_other_error_the_app_sends_is_printed_as_it_is_with_exit_1() {
    for code in ["version", "bad_request", "failed", "busy", "forbidden"] {
        let out = refused(code, "the app's reason", &["review"]);

        assert_eq!(error_line(&out), "akshually: the app's reason\n", "{code}");
    }
}

#[test]
fn an_app_that_speaks_another_protocol_version_is_told_to_restart() {
    let other = format!(r#"{{"v":{},"ok":{{}}}}"#, PROTOCOL + 1);
    let app = FakeApp::answering(vec![("start", Answer::Raw(other))]);
    let (_dir, cwd) = working_dir();

    let out = app.run(&cwd, &["start"]);

    assert_eq!(
        error_line(&out),
        format!(
            "akshually: the running akshually speaks protocol {}, this CLI {PROTOCOL}; restart akshually\n",
            PROTOCOL + 1
        )
    );
}

#[test]
fn a_reply_the_cli_cannot_read_exits_1() {
    let app = FakeApp::answering(vec![("start", Answer::Raw("not json".into()))]);
    let (_dir, cwd) = working_dir();

    let out = app.run(&cwd, &["start"]);

    assert!(error_line(&out).starts_with("akshually: akshually sent a reply this CLI doesn't understand"));
}

#[test]
fn an_app_that_closes_the_connection_unanswered_is_reported_as_gone() {
    let app = FakeApp::answering(vec![("review", Answer::Hangup)]);
    let (_dir, cwd) = working_dir();

    let out = app.run(&cwd, &["review"]);

    assert_eq!(
        error_line(&out),
        "akshually: the akshually app restarted (or quit) before it answered; run the command again\n"
    );
}

#[test]
fn with_no_app_running_and_launching_off_the_call_exits_1_saying_so() {
    let app = FakeApp::start();
    let elsewhere = TestDirs::new();
    let (_dir, cwd) = working_dir();

    let out = app.akshually(&cwd, &["review"]).env("AKSHUALLY_RUNTIME_DIR", elsewhere.runtime()).output().unwrap();

    assert!(error_line(&out).contains("the akshually app isn't running"), "{}", stderr_of(&out));
    assert!(app.requests().is_empty(), "the call reached an app on another runtime dir");
}

#[test]
fn version_prints_the_package_version() {
    let app = FakeApp::start();

    let out = app.run(&std::env::temp_dir(), &["--version"]);

    assert_eq!(stdout_of(&out), format!("akshually {}\n", env!("CARGO_PKG_VERSION")));
}

#[test]
fn a_usage_error_exits_2_without_asking_the_app() {
    let app = FakeApp::start();
    let (_dir, cwd) = working_dir();

    for args in [&["bogus"][..], &["review", "--bogus"], &["reply", "T1"], &["draft", "--lines", "lib.rs", "Hm."]] {
        let out = app.run(&cwd, args);

        assert_eq!(out.status.code(), Some(EXIT_USAGE), "{args:?}");
    }
    assert!(app.requests().is_empty());
}
