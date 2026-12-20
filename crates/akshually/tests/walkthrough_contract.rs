//! The CLI contract for `akshually walkthrough`, against a fake app: file and stdin input,
//! upfront JSON schema validation (exiting 2 without contacting the app), blocking outcome
//! printing in markdown and JSON, and acknowledgement.

mod support;

use std::path::PathBuf;

use serde_json::{Value, json};

use support::fixtures::TestDirs;
use support::{Answer, FakeApp, PR_URL, PROTOCOL, finish_with_stdin, stderr_of, stdout_of};

const EXIT_USAGE: i32 = 2;

fn working_dir() -> (TestDirs, PathBuf) {
    let dir = TestDirs::new();
    let cwd = dir.path().canonicalize().expect("canonicalize the working dir");
    (dir, cwd)
}

fn closed_walkthrough(session_id: &str) -> Answer {
    Answer::Ok(json!({ "outcome": "closed", "session": session_id }))
}

fn valid_doc() -> Value {
    json!({
        "title": "Auth flow",
        "steps": [
            {
                "id": "entry",
                "title": "Entry point",
                "body": "Starts at the router.",
                "pointers": [
                    {
                        "kind": "file",
                        "path": "lib/auth.ex",
                        "start_line": 1,
                        "end_line": 5,
                        "caption": "Verify"
                    }
                ]
            }
        ]
    })
}

fn request(op: &str, fields: Value) -> Value {
    let mut request = json!({ "v": PROTOCOL, "op": op });
    request.as_object_mut().unwrap().extend(fields.as_object().unwrap().clone());
    request
}

#[test]
fn walkthrough_reads_file_sends_request_prints_closed_and_acks() {
    let app = FakeApp::answering(vec![("walkthrough", closed_walkthrough("sess-1"))]);
    let (_dir, cwd) = working_dir();
    let file = cwd.join("walkthrough.json");
    let doc = valid_doc();
    std::fs::write(&file, serde_json::to_string(&doc).unwrap()).unwrap();

    let out = app.run(&cwd, &["walkthrough", file.to_str().unwrap()]);

    assert_eq!(stdout_of(&out), "Closed.\n");
    app.wait_for_connections(1);
    assert_eq!(
        app.requests(),
        [request("walkthrough", json!({ "cwd": cwd, "walkthrough": doc })), request("ack", json!({}))]
    );
}

#[test]
fn walkthrough_reads_stdin_and_prints_json_outcome_when_requested() {
    let app = FakeApp::answering(vec![("walkthrough", closed_walkthrough("sess-42"))]);
    let (_dir, cwd) = working_dir();
    let doc = valid_doc();
    let payload = serde_json::to_vec(&doc).unwrap();

    let out = finish_with_stdin(app.akshually(&cwd, &["walkthrough", "-", "--format", "json"]), &payload);

    let printed: Value = serde_json::from_str(&stdout_of(&out)).expect("stdout is JSON");
    assert_eq!(printed, json!({ "outcome": "closed", "session": "sess-42" }));
    app.wait_for_connections(1);
    assert_eq!(app.requests()[0], request("walkthrough", json!({ "cwd": cwd, "walkthrough": doc })));
}

#[test]
fn walkthrough_validates_schema_upfront_and_exits_2_without_calling_app() {
    let app = FakeApp::start();
    let (_dir, cwd) = working_dir();

    let invalid_cases: [(&str, String); 6] = [
        ("invalid JSON", "{not json".to_owned()),
        ("empty title", json!({ "title": "  ", "steps": [{ "title": "A", "body": "B" }] }).to_string()),
        ("empty steps", json!({ "title": "Auth", "steps": [] }).to_string()),
        (
            "duplicate step IDs",
            json!({
                "title": "Auth",
                "steps": [
                    { "id": "same", "title": "One", "body": "a" },
                    { "id": "same", "title": "Two", "body": "b" }
                ]
            })
            .to_string(),
        ),
        (
            "invalid line range",
            json!({
                "title": "Auth",
                "steps": [{
                    "title": "One",
                    "body": "a",
                    "pointers": [{ "kind": "file", "path": "a.rs", "start_line": 5, "end_line": 2 }]
                }]
            })
            .to_string(),
        ),
        (
            "blank step ID",
            json!({
                "title": "Auth",
                "steps": [{ "id": "  ", "title": "One", "body": "a" }]
            })
            .to_string(),
        ),
    ];

    for (label, input) in invalid_cases {
        let out = finish_with_stdin(app.akshually(&cwd, &["walkthrough", "-"]), input.as_bytes());
        assert_eq!(out.status.code(), Some(EXIT_USAGE), "{label}: expected exit 2, stderr was: {}", stderr_of(&out));
        assert!(!stderr_of(&out).is_empty(), "{label}: expected a stderr message");
    }

    assert!(app.requests().is_empty(), "invalid walkthroughs must never contact the app");
}

#[test]
fn walkthrough_review_attaches_non_blockingly_with_diff_pointers_and_prints_id() {
    let app = FakeApp::answering(vec![("walkthrough", Answer::Ok(json!({ "walkthrough": "W1" })))]);
    let (_dir, cwd) = working_dir();
    let doc = json!({
        "title": "Changeset overview",
        "steps": [{
            "id": "s1",
            "title": "Hunk",
            "body": "Explains the diff.",
            "pointers": [{ "kind": "diff", "path": "lib/auth.ex", "side": "new", "start_line": 2, "end_line": 4 }]
        }]
    });
    let file = cwd.join("review-wt.json");
    std::fs::write(&file, serde_json::to_string(&doc).unwrap()).unwrap();

    let out = app.run(&cwd, &["walkthrough", "--review", file.to_str().unwrap()]);

    assert_eq!(stdout_of(&out), "W1\n");
    app.wait_for_connections(1);
    assert_eq!(app.requests(), [request("walkthrough", json!({ "cwd": cwd, "review": true, "walkthrough": doc }))]);
}

#[test]
fn walkthrough_review_supports_pr_and_id_flags_from_stdin() {
    let app = FakeApp::answering(vec![("walkthrough", Answer::Ok(json!({ "walkthrough": "W2" })))]);
    let (_dir, cwd) = working_dir();
    let doc = valid_doc();
    let payload = serde_json::to_vec(&doc).unwrap();

    let out = finish_with_stdin(
        app.akshually(&cwd, &["walkthrough", "--review", "--pr", PR_URL, "--id", "W2", "-"]),
        &payload,
    );

    assert_eq!(stdout_of(&out), "W2\n");
    app.wait_for_connections(1);
    assert_eq!(
        app.requests(),
        [request("walkthrough", json!({ "cwd": cwd, "review": true, "pr": PR_URL, "id": "W2", "walkthrough": doc }))]
    );
}

#[test]
fn walkthrough_standalone_rejects_diff_pointers_upfront_with_exit_2() {
    let app = FakeApp::start();
    let (_dir, cwd) = working_dir();
    let doc = json!({
        "title": "Standalone",
        "steps": [{
            "title": "Bad",
            "body": "Not allowed here.",
            "pointers": [{ "kind": "diff", "path": "lib/auth.ex", "start_line": 1, "end_line": 2 }]
        }]
    });

    let out = finish_with_stdin(app.akshually(&cwd, &["walkthrough", "-"]), doc.to_string().as_bytes());
    assert_eq!(out.status.code(), Some(EXIT_USAGE), "stderr: {}", stderr_of(&out));
    assert!(app.requests().is_empty());
}

#[test]
fn walkthrough_prints_round_markdown_and_json_with_session_and_walkthrough_anchors() {
    let round_payload = json!({
        "outcome": "round",
        "number": 1,
        "session": "sess-99",
        "threads": [
            {
                "id": "T1",
                "anchor": { "kind": "walkthrough", "walkthrough": "W1" },
                "excerpt": "",
                "comments": [{ "author": "human", "body": "Add an overview", "round": 1 }]
            },
            {
                "id": "T2",
                "anchor": { "kind": "step", "walkthrough": "W1", "step": "entry" },
                "excerpt": "Entry point",
                "comments": [{ "author": "human", "body": "Clarify entry", "round": 1 }]
            },
            {
                "id": "T3",
                "anchor": {
                    "kind": "step_lines",
                    "walkthrough": "W1",
                    "step": "entry",
                    "path": "lib/auth.ex",
                    "start": 2,
                    "end": 3
                },
                "excerpt": "  def ok, do: :ok\n",
                "comments": [{ "author": "human", "body": "Why ok?", "round": 1 }]
            }
        ]
    });

    let app = FakeApp::answering(vec![
        ("walkthrough", Answer::Ok(round_payload.clone())),
        ("walkthrough", Answer::Ok(round_payload.clone())),
    ]);
    let (_dir, cwd) = working_dir();
    let file = cwd.join("walkthrough.json");
    std::fs::write(&file, serde_json::to_string(&valid_doc()).unwrap()).unwrap();

    let md = app.run(&cwd, &["walkthrough", file.to_str().unwrap()]);
    let md_out = stdout_of(&md);
    assert!(md_out.starts_with("# Round 1\n"), "markdown started with: {md_out}");
    assert!(md_out.contains("Session: sess-99"), "missing Session ID: {md_out}");
    assert!(md_out.contains("--session sess-99"), "missing --session hint: {md_out}");
    assert!(md_out.contains("## T1 · Walkthrough W1"), "missing T1 heading: {md_out}");
    assert!(md_out.contains("## T2 · Walkthrough W1, Step entry"), "missing T2 heading: {md_out}");
    assert!(
        md_out.contains("## T3 · Walkthrough W1, Step entry, lib/auth.ex lines 2-3"),
        "missing T3 heading: {md_out}"
    );
    assert!(md_out.contains("def ok, do: :ok"), "missing T3 excerpt: {md_out}");

    let js = app.run(&cwd, &["walkthrough", "--session", "sess-99", "--format", "json"]);
    let printed: Value = serde_json::from_str(&stdout_of(&js)).expect("stdout is JSON");
    assert_eq!(printed["outcome"], "round");
    assert_eq!(printed["session"], "sess-99");
    assert_eq!(printed["threads"].as_array().unwrap().len(), 3);
}

#[test]
fn reply_resolve_and_walkthrough_support_session_flag() {
    let app = FakeApp::answering(vec![
        ("reply", Answer::Ok(json!({}))),
        ("resolve", Answer::Ok(json!({}))),
        ("walkthrough", closed_walkthrough("sess-77")),
    ]);
    let (_dir, cwd) = working_dir();
    let file = cwd.join("revised.json");
    let doc = valid_doc();
    std::fs::write(&file, serde_json::to_string(&doc).unwrap()).unwrap();

    let out = app.run(&cwd, &["reply", "--session", "sess-77", "T1", "Updated!"]);
    assert!(out.status.success(), "reply failed: {}", stderr_of(&out));

    let out = app.run(&cwd, &["resolve", "--session", "sess-77", "T1"]);
    assert!(out.status.success(), "resolve failed: {}", stderr_of(&out));

    let out = app.run(&cwd, &["walkthrough", "--session", "sess-77", file.to_str().unwrap()]);
    assert_eq!(stdout_of(&out), "Closed.\n");

    app.wait_for_connections(3);
    let requests = app.requests();
    assert_eq!(
        requests[0],
        request("reply", json!({ "cwd": cwd, "session": "sess-77", "thread": "T1", "body": "Updated!" }))
    );
    assert_eq!(requests[1], request("resolve", json!({ "cwd": cwd, "session": "sess-77", "thread": "T1" })));
    assert_eq!(requests[2], request("walkthrough", json!({ "cwd": cwd, "session": "sess-77", "walkthrough": doc })));
}

#[test]
fn walkthrough_review_supports_thread_flag_and_rejects_thread_with_id() {
    let app = FakeApp::answering(vec![("walkthrough", Answer::Ok(json!({ "walkthrough": "W1" })))]);
    let (_dir, cwd) = working_dir();
    let doc = valid_doc();
    let file = cwd.join("targeted.json");
    std::fs::write(&file, serde_json::to_string(&doc).unwrap()).unwrap();

    let out = app.run(&cwd, &["walkthrough", "--review", "--thread", "T3", file.to_str().unwrap()]);
    assert_eq!(stdout_of(&out), "W1\n");

    let out = finish_with_stdin(
        app.akshually(&cwd, &["walkthrough", "--review", "--pr", PR_URL, "--thread", "T4", "-"]),
        serde_json::to_string(&doc).unwrap().as_bytes(),
    );
    assert_eq!(stdout_of(&out), "W1\n");

    // Combining --thread and --id is a usage error (exit 2) without calling the app.
    let bad = app
        .akshually(&cwd, &["walkthrough", "--review", "--thread", "T1", "--id", "W1", file.to_str().unwrap()])
        .output()
        .unwrap();
    assert_eq!(bad.status.code(), Some(EXIT_USAGE));

    app.wait_for_connections(2);
    let requests = app.requests();
    assert_eq!(
        requests[0],
        request("walkthrough", json!({ "cwd": cwd, "review": true, "thread": "T3", "walkthrough": doc }))
    );
    assert_eq!(
        requests[1],
        request("walkthrough", json!({ "cwd": cwd, "review": true, "pr": PR_URL, "thread": "T4", "walkthrough": doc }))
    );
}

#[test]
fn reply_and_resolve_with_missing_session_omit_walkthrough_hint() {
    let app = FakeApp::answering(vec![
        ("reply", Answer::Err("no_session", "no Session missing-id")),
        ("resolve", Answer::Err("no_session", "no Session missing-id")),
    ]);
    let (_dir, cwd) = working_dir();

    let out = app.run(&cwd, &["reply", "--session", "missing-id", "T1", "Hello"]);
    assert!(!out.status.success());
    let err = stderr_of(&out);
    assert!(err.contains("no Session missing-id"), "stderr was: {err}");
    assert!(!err.contains("walkthrough --session"), "unexpected impossible hint in: {err}");

    let out = app.run(&cwd, &["resolve", "--session", "missing-id", "T1"]);
    assert!(!out.status.success());
    let err = stderr_of(&out);
    assert!(err.contains("no Session missing-id"), "stderr was: {err}");
    assert!(!err.contains("walkthrough --session"), "unexpected impossible hint in: {err}");
}
