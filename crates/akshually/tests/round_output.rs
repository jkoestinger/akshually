//! What `review` prints for each outcome the app can reply with, as markdown and as JSON. The
//! replies are shaped as the backend sends them (`Akshually.Reviewing.Wire`): what is not set on
//! a Thread is left out.

mod support;

use serde_json::{Value, json};

use support::fixtures::TestDirs;
use support::{Answer, FakeApp, PR_URL, stdout_of};

/// What `akshually review args` prints when the app replies with `outcome`, and whether the CLI
/// acknowledged it.
fn review_printing(outcome: Value, args: &[&str]) -> String {
    let app = FakeApp::answering(vec![("review", Answer::Ok(outcome))]);
    let dir = TestDirs::new();

    let out = app.run(dir.path(), &[&["review"], args].concat());

    let printed = stdout_of(&out);
    app.wait_for_connections(1);
    let ops: Vec<Value> = app.requests().iter().map(|r| r["op"].clone()).collect();
    assert_eq!(ops, ["review", "ack"], "the outcome was printed, then acknowledged");
    printed
}

fn markdown(outcome: Value) -> String {
    review_printing(outcome, &[])
}

fn json_of(outcome: Value) -> Value {
    let printed = review_printing(outcome, &["--format", "json"]);
    serde_json::from_str(&printed).expect("stdout is JSON")
}

fn round(threads: Value) -> Value {
    json!({ "outcome": "round", "number": 1, "threads": threads })
}

fn thread(id: &str, anchor: Value, excerpt: &str, comments: Value) -> Value {
    json!({ "id": id, "anchor": anchor, "excerpt": excerpt, "comments": comments })
}

fn human(body: &str) -> Value {
    json!({ "author": "human", "body": body, "round": 1 })
}

const ROUND_INTRO: &str = "# Round 1\n\
    \n\
    The human handed over 2 Threads. Address each one, answer it with `akshually reply <thread> \"…\"` \
    or `akshually resolve <thread>`, then run `akshually review` again.\n";

#[test]
fn a_round_prints_one_section_per_thread_with_the_anchored_code_and_the_comments() {
    let lines = json!({ "kind": "lines", "path": "lib.rs", "side": "new", "start": 2, "end": 3 });
    let old = json!({ "kind": "lines", "path": "lib.rs", "side": "old", "start": 1, "end": 1 });
    let threads = json!([
        thread("T1", lines, "fn b() {}\nfn c() {}\n", json!([human("Why two?\n\n- one is enough")])),
        thread("T2", old, "fn a() {}\n", json!([human("Keep `a`.")])),
    ]);

    assert_eq!(
        markdown(round(threads)),
        format!(
            "{ROUND_INTRO}\n\
             ## T1 · lib.rs, new lines 2-3\n\
             \n\
             ```\n\
             fn b() {{}}\n\
             fn c() {{}}\n\
             ```\n\
             \n\
             Why two?\n\
             \n\
             - one is enough\n\
             \n\
             ## T2 · lib.rs, old line 1\n\
             \n\
             ```\n\
             fn a() {{}}\n\
             ```\n\
             \n\
             Keep `a`.\n"
        )
    );
}

#[test]
fn a_file_thread_and_a_review_thread_are_headed_without_code() {
    let threads = json!([
        thread("T1", json!({ "kind": "file", "path": "lib.rs" }), "", json!([human("Split this file.")])),
        thread("T2", json!({ "kind": "review" }), "", json!([human("Add a changelog entry.")])),
    ]);

    assert_eq!(
        markdown(round(threads)),
        format!(
            "{ROUND_INTRO}\n\
             ## T1 · lib.rs, whole file\n\
             \n\
             Split this file.\n\
             \n\
             ## T2 · whole Review\n\
             \n\
             Add a changelog entry.\n"
        )
    );
}

#[test]
fn a_suggestion_follows_its_comment_as_the_replacement_for_the_anchored_lines() {
    let anchor = json!({ "kind": "lines", "path": "lib.rs", "side": "new", "start": 2, "end": 3 });
    let comment = json!({ "author": "human", "body": "Merge these.", "round": 1, "suggestion": "fn bc() {}\n" });
    let threads = json!([thread("T1", anchor, "fn b() {}\nfn c() {}\n", json!([comment]))]);

    let printed = markdown(round(threads));

    assert!(
        printed.ends_with(
            "## T1 · lib.rs, new lines 2-3\n\
             \n\
             ```\n\
             fn b() {}\n\
             fn c() {}\n\
             ```\n\
             \n\
             Merge these.\n\
             \n\
             Suggested change to lib.rs, new lines 2-3:\n\
             \n\
             ```\n\
             fn bc() {}\n\
             ```\n"
        ),
        "{printed}"
    );
}

#[test]
fn code_that_holds_backticks_gets_a_longer_fence() {
    let anchor = json!({ "kind": "lines", "path": "lib.md", "side": "new", "start": 1, "end": 1 });
    let threads = json!([thread("T1", anchor, "```rust\n", json!([human("Close it.")]))]);

    let printed = markdown(round(threads));

    assert!(printed.contains("\n````\n```rust\n````\n"), "{printed}");
}

#[test]
fn an_outdated_thread_is_marked_and_shows_the_code_it_was_written_against() {
    let anchor = json!({ "kind": "lines", "path": "lib.rs", "side": "new", "start": 2, "end": 3 });
    let mut outdated = thread("T1", anchor, "fn b() {}\nfn c() {}\n", json!([human("Why two?")]));
    outdated["outdated"] = json!(true);

    let printed = markdown(round(json!([outdated])));

    assert!(
        printed.ends_with(
            "## T1 · lib.rs, new lines 2-3 · Outdated\n\
             \n\
             This code is no longer in the Changeset; the Thread was written against it:\n\
             \n\
             ```\n\
             fn b() {}\n\
             fn c() {}\n\
             ```\n\
             \n\
             Why two?\n"
        ),
        "{printed}"
    );
}

#[test]
fn a_reopened_thread_is_marked_and_a_reply_goes_out_under_its_thread() {
    let line3 = json!({ "kind": "lines", "path": "lib.rs", "side": "new", "start": 3, "end": 3 });
    let line2 = json!({ "kind": "lines", "path": "lib.rs", "side": "new", "start": 2, "end": 2 });
    let mut reopened = thread("T1", line3, "fn c() {}\n", json!([]));
    reopened["reopened"] = json!(true);
    let reply = thread("T2", line2, "fn b() {}\n", json!([human("To what?")]));

    let printed = markdown(round(json!([reopened, reply])));

    assert!(
        printed.ends_with(
            "## T1 · lib.rs, new line 3 · Reopened\n\
             \n\
             The human reopened this Thread: it isn't dealt with yet.\n\
             \n\
             ```\n\
             fn c() {}\n\
             ```\n\
             \n\
             ## T2 · lib.rs, new line 2\n\
             \n\
             ```\n\
             fn b() {}\n\
             ```\n\
             \n\
             To what?\n"
        ),
        "{printed}"
    );
}

#[test]
fn a_thread_of_a_stack_names_its_pull_request_in_its_heading() {
    let mut marked = thread("T1", json!({ "kind": "file", "path": "lib.rs" }), "", json!([human("Hm.")]));
    marked["pull_request"] = json!(PR_URL);
    marked["pull_request_name"] = json!("acme/web #7");

    let printed = markdown(round(json!([marked])));

    assert!(printed.contains("\n## T1 · acme/web #7 · lib.rs, whole file\n"), "{printed}");
}

#[test]
fn a_round_as_json_has_what_the_backend_left_out_filled_in() {
    let anchor = json!({ "kind": "lines", "path": "lib.rs", "side": "new", "start": 2, "end": 3 });
    let threads = json!([thread("T1", anchor.clone(), "fn b() {}\nfn c() {}\n", json!([human("Why two?")]))]);

    assert_eq!(
        json_of(round(threads)),
        json!({
            "outcome": "round",
            "number": 1,
            "threads": [{
                "id": "T1",
                "anchor": anchor,
                "excerpt": "fn b() {}\nfn c() {}\n",
                "comments": [{"author": "human", "body": "Why two?", "round": 1}],
                "resolved": null,
                "outdated": false,
                "reopened": false,
            }],
        })
    );
}

#[test]
fn a_round_as_json_says_who_resolved_a_thread_and_flags_a_reopened_one() {
    let mut resolved = thread("T1", json!({ "kind": "review" }), "", json!([human("Done?")]));
    resolved["resolved"] = json!("agent");
    let mut reopened = thread("T2", json!({ "kind": "review" }), "", json!([]));
    reopened["reopened"] = json!(true);

    let printed = json_of(round(json!([resolved, reopened])));

    assert_eq!(printed["threads"][0]["resolved"], "agent");
    assert_eq!(printed["threads"][1]["reopened"], true);
    assert_eq!(printed["threads"][1]["comments"], json!([]));
}

#[test]
fn a_thread_of_a_stack_keeps_its_pull_request_in_json() {
    let mut marked = thread("T1", json!({ "kind": "review" }), "", json!([]));
    marked["pull_request"] = json!(PR_URL);
    marked["pull_request_name"] = json!("acme/web #7");

    let printed = json_of(round(json!([marked])));

    assert_eq!(printed["threads"][0]["pull_request"], PR_URL);
    assert_eq!(printed["threads"][0]["pull_request_name"], "acme/web #7");
}

#[test]
fn approved_abandoned_and_closed_print_their_one_line_and_their_json_outcome() {
    let cases = [
        (json!({ "outcome": "approved" }), "Approved.\n"),
        (
            json!({ "outcome": "abandoned" }),
            "Abandoned: the human closed this Session without a Verdict. Stop working on this change.\n",
        ),
        (
            json!({ "outcome": "closed" }),
            "Closed: the human finished with your co-review. There is nothing left to do.\n",
        ),
    ];
    for (outcome, line) in cases {
        assert_eq!(markdown(outcome.clone()), line);
        assert_eq!(review_printing(outcome.clone(), &["--format", "json"]), format!("{outcome}\n"));
    }
}

#[test]
fn a_published_pull_request_prints_the_verdict_and_the_review_link() {
    let url = format!("{PR_URL}#pullrequestreview-1");
    let outcome = json!({ "outcome": "published", "verdict": "request_changes", "url": url });

    assert_eq!(markdown(outcome.clone()), format!("Published with the Verdict request changes: {url}\n"));
    assert_eq!(json_of(outcome.clone()), outcome);
}

#[test]
fn a_published_stack_prints_one_line_per_pull_request_in_stack_order() {
    let outcome = json!({
        "outcome": "published",
        "verdict": "approve",
        "url": "https://forge.test/acme/web/pull/2#review",
        "pull_requests": [
            { "name": "acme/web #1", "url": "https://forge.test/acme/web/pull/1" },
            {
                "name": "acme/web #2",
                "url": "https://forge.test/acme/web/pull/2",
                "verdict": "feedback",
                "review": "https://forge.test/acme/web/pull/2#review"
            },
        ],
    });

    assert_eq!(
        markdown(outcome.clone()),
        "Published: the human published their Review of at least one Pull Request of this Stack, as follows.\n\
         - acme/web #1: not Published\n\
         - acme/web #2: Published with the Verdict feedback: https://forge.test/acme/web/pull/2#review\n"
    );
    assert_eq!(json_of(outcome.clone()), outcome);
}

#[test]
fn an_abandoned_stack_says_what_an_abandoned_session_says_and_keeps_its_pull_requests_in_json() {
    let outcome = json!({
        "outcome": "abandoned",
        "pull_requests": [{ "name": "acme/web #1", "url": "https://forge.test/acme/web/pull/1" }],
    });

    assert!(markdown(outcome.clone()).starts_with("Abandoned: "));
    assert_eq!(json_of(outcome.clone()), outcome);
}

#[test]
fn a_co_review_round_tells_the_agent_to_answer_with_the_pull_request() {
    let threads =
        json!([thread("T1", json!({ "kind": "file", "path": "README.md" }), "", json!([human("Which docs?")]))]);

    let printed = review_printing(round(threads), &["--pr", PR_URL]);

    assert_eq!(
        printed,
        format!(
            "# Round 1\n\
             \n\
             The human handed over 1 Thread. Address each one, answer it with \
             `akshually reply --pr {PR_URL} <thread> \"…\"` or `akshually resolve --pr {PR_URL} <thread>`, \
             then run `akshually review --pr {PR_URL}` again.\n\
             \n\
             ## T1 · README.md, whole file\n\
             \n\
             Which docs?\n"
        )
    );
}

#[test]
fn a_walkthrough_requested_thread_is_marked_in_markdown_and_json() {
    let mut with_note = thread(
        "T1",
        json!({ "kind": "lines", "path": "lib.rs", "side": "new", "start": 2, "end": 3 }),
        "fn b() {}\nfn c() {}\n",
        json!([human("Explain how these interact.")]),
    );
    with_note["walkthrough_requested"] = json!(true);

    let mut no_note = thread("T2", json!({ "kind": "file", "path": "lib.rs" }), "", json!([human("")]));
    no_note["walkthrough_requested"] = json!(true);

    let printed = markdown(round(json!([with_note.clone(), no_note.clone()])));
    assert!(
        printed.ends_with(
            "## T1 · lib.rs, new lines 2-3 · Walkthrough requested\n\
             \n\
             ```\n\
             fn b() {}\n\
             fn c() {}\n\
             ```\n\
             \n\
             Explain how these interact.\n\
             \n\
             ## T2 · lib.rs, whole file · Walkthrough requested\n"
        ),
        "{printed}"
    );

    let js = json_of(round(json!([with_note, no_note])));
    assert_eq!(js["threads"][0]["walkthrough_requested"], true);
    assert_eq!(js["threads"][1]["walkthrough_requested"], true);
}

#[test]
fn linked_walkthrough_ids_are_shown_in_markdown_and_json() {
    let mut linked =
        thread("T1", json!({ "kind": "file", "path": "lib.rs" }), "", json!([human("Add one more step.")]));
    linked["walkthrough_requested"] = json!(true);
    linked["walkthroughs"] = json!(["W1", "W2"]);

    let printed = markdown(round(json!([linked.clone()])));
    assert!(
        printed.contains("## T1 · lib.rs, whole file · Walkthrough requested · Walkthrough: W1, W2\n"),
        "{printed}"
    );

    let js = json_of(round(json!([linked])));
    assert_eq!(js["threads"][0]["walkthroughs"], json!(["W1", "W2"]));
}
