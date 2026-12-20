//! What `review` prints: the CLI, not the app, formats the outcome, so stdout is defined here.

use std::fmt::Write;

use akshually::{Anchor, MemberOutcome, Outcome, Round, Thread, fence_for};

/// What `review --format markdown` prints for `outcome`; `pr` is the Pull Request the agent
/// co-reviews, if any, which its commands must name.
pub(crate) fn outcome_markdown(outcome: &Outcome, pr: Option<&str>) -> String {
    match outcome {
        Outcome::Round(round) => round_markdown(round, pr),
        Outcome::Approved => "Approved.\n".to_owned(),
        Outcome::Abandoned { .. } => {
            "Abandoned: the human closed this Session without a Verdict. Stop working on this change.\n".to_owned()
        }
        Outcome::Published { verdict, url, pull_requests } if pull_requests.is_empty() => {
            format!("Published with the Verdict {verdict}: {url}\n")
        }
        Outcome::Published { pull_requests, .. } => stack_published_markdown(pull_requests),
        Outcome::Closed { session: Some(_) } => "Closed.\n".to_owned(),
        Outcome::Closed { session: None } => {
            "Closed: the human finished with your co-review. There is nothing left to do.\n".to_owned()
        }
    }
}

/// The outcome of a Stack with a Review Published: its first line says which Ending it was, and one
/// line per Pull Request follows, in Stack order.
fn stack_published_markdown(pull_requests: &[MemberOutcome]) -> String {
    let mut out =
        "Published: the human published their Review of at least one Pull Request of this Stack, as follows.\n"
            .to_owned();
    for pull_request in pull_requests {
        let MemberOutcome { name, verdict, review, .. } = pull_request;
        let _ = match (verdict, review) {
            (Some(verdict), Some(review)) => writeln!(out, "- {name}: Published with the Verdict {verdict}: {review}"),
            _ => writeln!(out, "- {name}: not Published"),
        };
    }
    out
}

/// A Round as markdown: one section per Thread, headed by its stable ID and Anchor, with the
/// anchored code and then each Comment's markdown body.
fn round_markdown(round: &Round, pr: Option<&str>) -> String {
    let count = round.threads.len();
    let plural = if count == 1 { "" } else { "s" };
    let mut out = if let Some(session_id) = round.session.as_deref() {
        format!(
            "# Round {}\n\nSession: {session_id}\n\nThe human handed over {count} Thread{plural}. Address each one, \
             answer it with `akshually reply --session {session_id} <thread> \"…\"` or \
             `akshually resolve --session {session_id} <thread>`, then run \
             `akshually walkthrough --session {session_id} [<file>]` again.\n",
            round.number,
        )
    } else {
        let pr = pr.map(|url| format!(" --pr {url}")).unwrap_or_default();
        format!(
            "# Round {}\n\nThe human handed over {count} Thread{plural}. Address each one, answer it with \
             `akshually reply{pr} <thread> \"…\"` or `akshually resolve{pr} <thread>`, then run \
             `akshually review{pr}` again.\n",
            round.number,
        )
    };
    for thread in &round.threads {
        thread_markdown(&mut out, thread);
    }
    out
}

fn thread_markdown(out: &mut String, thread: &Thread) {
    let outdated = if thread.outdated { " · Outdated" } else { "" };
    let reopened = if thread.reopened { " · Reopened" } else { "" };
    let walkthrough_requested = if thread.walkthrough_requested { " · Walkthrough requested" } else { "" };
    let walkthroughs = if thread.walkthroughs.is_empty() {
        String::new()
    } else {
        format!(" · Walkthrough: {}", thread.walkthroughs.join(", "))
    };
    let pull_request = thread.pull_request.as_ref().map(|m| format!("{} · ", m.pull_request_name)).unwrap_or_default();
    let _ = writeln!(
        out,
        "\n## {} · {pull_request}{}{outdated}{reopened}{walkthrough_requested}{walkthroughs}",
        thread.id, thread.anchor
    );
    if thread.reopened {
        out.push_str("\nThe human reopened this Thread: it isn't dealt with yet.\n");
    }
    if thread.outdated {
        match thread.anchor {
            Anchor::Step { .. } | Anchor::StepLines { .. } => {
                out.push_str("\nThis Step was removed from the Walkthrough; the Thread was written against it:\n");
            }
            _ => {
                out.push_str("\nThis code is no longer in the Changeset; the Thread was written against it:\n");
            }
        }
    }
    match thread.anchor {
        Anchor::Lines { .. } | Anchor::StepLines { .. } => {
            out.push('\n');
            code_block(out, &thread.excerpt);
        }
        Anchor::Step { .. } if thread.outdated && !thread.excerpt.is_empty() => {
            out.push('\n');
            code_block(out, &thread.excerpt);
        }
        _ => {}
    }
    for comment in &thread.comments {
        let body = comment.body.trim_end();
        if !body.is_empty() {
            let _ = writeln!(out, "\n{body}");
        }
        if let (Some(code), Anchor::Lines { .. }) = (&comment.suggestion, &thread.anchor) {
            let _ = writeln!(out, "\nSuggested change to {}:\n", thread.anchor);
            code_block(out, code);
        }
    }
}

/// `code` in a fence it can't close.
fn code_block(out: &mut String, code: &str) {
    let fence = fence_for(code);
    let _ = write!(out, "{fence}\n{code}");
    if !code.ends_with('\n') {
        out.push('\n');
    }
    let _ = writeln!(out, "{fence}");
}
