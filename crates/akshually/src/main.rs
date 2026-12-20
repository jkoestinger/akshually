//! The single `akshually` binary: the CLI agents call, and (`akshually app`) the app itself.

#![warn(clippy::unwrap_used)] // Tests may unwrap; production code may not (CODING_STANDARDS.md).

mod backend;
mod embedded;
mod launch;
mod render;
mod window;

use std::io::{self, Write};
use std::path::Path;
use std::process::ExitCode;

use anyhow::{Context, Result};
use clap::{Parser, Subcommand};

use akshually::{
    Anchor, LocalOptions, NewComment, Outcome, Paths, Side, ThreadId, WalkthroughValidationError,
    backend_start::current_exe,
    ipc::{self, ClientError, Connection, ErrorCode},
    update::{Releases, Updater},
    validate_walkthrough_json,
};

/// The agent skill `agent-help` prints.
const SKILL: &str = include_str!("../../../skills/akshually/SKILL.md");

/// What a call that fails exits with, its error explained on stderr. 2 is left to usage errors,
/// which clap reports with it (and upfront Walkthrough JSON validation uses it too). Every
/// outcome of `review` or `walkthrough` exits 0: agent shells show any other code as a failed
/// command, so stdout tells the outcomes apart (ADR 0002).
const EXIT_ERROR: u8 = 1;
const EXIT_USAGE: u8 = 2;

#[derive(Parser)]
#[command(version, about = "Human-in-the-loop code review for agents")]
struct Cli {
    /// With no command, opens the app (as the `.desktop` entry and the macOS `.app` do).
    #[command(subcommand)]
    command: Option<Command>,
}

#[derive(Subcommand)]
enum Command {
    /// Snapshot the working tree as the Session base before you start working, so `review`
    /// shows the human only your changes, not uncommitted work that was already there.
    /// Returns at once.
    Start,
    /// Ask the human to review your local work: this branch against its merge-base with the
    /// default branch, plus uncommitted changes and untracked files. Blocks until the human
    /// answers, prints what they did (markdown, or JSON with `--format json`) and exits 0; the
    /// first line says which outcome it was: `# Round N` (address it, reply to or resolve its
    /// Threads, then run `review` again), `Approved.`, or `Abandoned: …` (stop working on it).
    /// Exits 1 on error. After `draft` on this branch, it hands your Drafts to the human
    /// instead: a Round holds their questions, and `Closed: …` ends the co-review. With
    /// `--pr <url>`, hand your Drafts on that Pull Request to the human: `Published with the
    /// Verdict …` gives the Verdict and the review's link.
    Review(ReviewArgs),
    /// Reply to a Thread of this branch's Session (or with `--pr` / `--session`, of that
    /// Session), e.g. `akshually reply T3 "Done: …"`. The human sees it at once; returns
    /// immediately.
    Reply {
        /// The Pull Request you co-review, instead of this branch.
        #[arg(long, value_name = "URL", conflicts_with = "session")]
        pr: Option<String>,
        /// The standalone Walkthrough Session ID, instead of this branch.
        #[arg(long, value_name = "ID", conflicts_with = "pr")]
        session: Option<String>,
        /// The Thread ID from the Round, e.g. `T3`.
        thread: String,
        /// Markdown, `-` to read it from stdin.
        body: String,
    },
    /// Mark a Thread of this branch's Session (or with `--pr` / `--session`, of that Session)
    /// Resolved, e.g. `akshually resolve T3`. The human can reopen it. Returns immediately.
    Resolve {
        /// The Pull Request you co-review, instead of this branch.
        #[arg(long, value_name = "URL", conflicts_with = "session")]
        pr: Option<String>,
        /// The standalone Walkthrough Session ID, instead of this branch.
        #[arg(long, value_name = "ID", conflicts_with = "pr")]
        session: Option<String>,
        /// The Thread ID from the Round, e.g. `T3`.
        thread: String,
    },
    /// As co-Reviewer of a Pull Request (`--pr <url>`) or of this branch's local work, add a
    /// Draft for the human to keep, edit, discard or question, e.g.
    /// `akshually draft --pr <url> --lines src/lib.rs:2-3 "…"`. Prints its Thread ID. Then run
    /// `akshually review` (with the same `--pr`) to hand your Drafts to the human.
    Draft(DraftArgs),
    /// Open a standalone concept Walkthrough from a JSON file (or `-` for stdin) and block until
    /// the human closes it (`Closed.`), exiting 0. Exits 2 on invalid Walkthrough JSON.
    Walkthrough(WalkthroughArgs),
    /// Print the guide for agents: the review loop, the commands and the exit codes. It is
    /// also a `SKILL.md` you can install as an agent skill.
    AgentHelp,
    /// Update akshually to the newest release, in place: the newest stable one, or with a
    /// pre-release installed, the newest of any. Tells a running app, which then offers to
    /// restart into it. Exits 0 when it updated or was already up to date, 1 on error.
    Update,
    /// Run the app (launched by the first CLI call).
    #[command(hide = true)]
    App {
        /// Serve the CLI without a window, and WebKitGTK is not needed. The pages answer only the Window, so
        /// there is nothing to open in a browser.
        #[arg(long)]
        headless: bool,
    },
}

impl Command {
    /// The Pull Request the command names with `--pr`, if any.
    fn pr(&self) -> Option<&str> {
        match self {
            Command::Review(ReviewArgs { pr, .. })
            | Command::Draft(DraftArgs { pr, .. })
            | Command::Walkthrough(WalkthroughArgs { pr, .. })
            | Command::Reply { pr, .. }
            | Command::Resolve { pr, .. } => pr.as_deref(),
            Command::Start | Command::AgentHelp | Command::Update | Command::App { .. } => None,
        }
    }

    /// The standalone Walkthrough Session the command names with `--session`, if any.
    fn session(&self) -> Option<&str> {
        match self {
            Command::Walkthrough(WalkthroughArgs { session, .. })
            | Command::Reply { session, .. }
            | Command::Resolve { session, .. } => session.as_deref(),
            _ => None,
        }
    }
}

#[derive(clap::Args)]
struct ReviewArgs {
    /// Review the changes since HEAD's merge-base with this ref, instead of the default branch.
    #[arg(long, value_name = "REF", conflicts_with = "range")]
    base: Option<String>,
    /// Include untracked, non-ignored files, whatever the human's setting says.
    #[arg(long, conflicts_with = "no_untracked")]
    untracked: bool,
    /// Leave out untracked files, whatever the human's setting says.
    #[arg(long)]
    no_untracked: bool,
    /// Review exactly a commit range instead: `<from>..<to>`, or `<from>...<to>` for the
    /// changes since their merge-base. Uncommitted work is not part of it.
    #[arg(value_name = "RANGE", conflicts_with_all = ["untracked", "no_untracked"])]
    range: Option<String>,
    /// How to print the outcome: markdown, or JSON (`{"outcome":"round",...}`).
    #[arg(long, value_enum, default_value_t = Format::Markdown)]
    format: Format,
    /// Co-review this Pull Request instead of your local work: the human gets your Drafts.
    #[arg(long, value_name = "URL", conflicts_with_all = ["base", "untracked", "no_untracked", "range"])]
    pr: Option<String>,
}

#[derive(clap::Args)]
#[command(group(clap::ArgGroup::new("anchor").required(true).args(["lines", "file", "review"])))]
struct DraftArgs {
    /// The Pull Request you co-review; without it, this branch's local work.
    #[arg(long, value_name = "URL")]
    pr: Option<String>,
    /// Anchor to lines of a file, 1-based and inclusive: `src/lib.rs:2-3` or `src/lib.rs:2`.
    #[arg(long, value_name = "PATH:N[-M]", value_parser = parse_lines)]
    lines: Option<(String, u32, u32)>,
    /// With `--lines`: count them in the old version of the file, not the new one.
    #[arg(long, requires = "lines")]
    old: bool,
    /// Anchor to a whole file.
    #[arg(long, value_name = "PATH")]
    file: Option<String>,
    /// Anchor to the Review as a whole.
    #[arg(long)]
    review: bool,
    /// Markdown, `-` to read it from stdin. A ```suggestion fence proposes the exact new code
    /// for new-side lines.
    body: String,
}

impl DraftArgs {
    fn anchor(&self) -> Anchor {
        match (&self.lines, &self.file) {
            (Some((path, start, end)), _) => {
                Anchor::lines(if self.old { Side::Old } else { Side::New }, path, *start..=*end)
            }
            (None, Some(path)) => Anchor::file(path),
            (None, None) => Anchor::Review,
        }
    }
}

/// `PATH:N` or `PATH:N-M`.
fn parse_lines(value: &str) -> Result<(String, u32, u32), String> {
    let bad = || format!("expected PATH:N or PATH:N-M, got `{value}`");
    let (path, range) = value.rsplit_once(':').ok_or_else(bad)?;
    let (start, end) = range.split_once('-').unwrap_or((range, range));
    let (start, end) = (start.parse().map_err(|_| bad())?, end.parse().map_err(|_| bad())?);
    if path.is_empty() || start == 0 || start > end {
        return Err(bad());
    }
    Ok((path.to_owned(), start, end))
}

#[derive(clap::Args)]
struct WalkthroughArgs {
    /// Attach or update a Walkthrough on a Review Session and return immediately with its `W#` ID.
    #[arg(long, conflicts_with = "session")]
    review: bool,
    /// With `--review`: target this Pull Request's Review Session instead of this branch.
    #[arg(long, value_name = "URL", requires = "review")]
    pr: Option<String>,
    /// With `--review`: update an existing Walkthrough by ID (e.g. `W1`) instead of creating one.
    #[arg(long, value_name = "W#", requires = "review")]
    id: Option<String>,
    /// With `--review`: link the new Walkthrough to the triggering Thread (e.g. `T3`).
    #[arg(long, value_name = "T#", requires = "review", conflicts_with = "id")]
    thread: Option<String>,
    /// Reconnect to an existing standalone Walkthrough Session by ID.
    #[arg(long, value_name = "ID")]
    session: Option<String>,
    /// How to print the outcome: markdown, or JSON (`{"outcome":"closed",...}`).
    #[arg(long, value_enum, default_value_t = Format::Markdown)]
    format: Format,
    /// Path to a Walkthrough JSON document, or `-` to read it from stdin.
    #[arg(value_name = "FILE", required_unless_present = "session")]
    file: Option<String>,
}

#[derive(Clone, Copy, clap::ValueEnum)]
enum Format {
    Markdown,
    Json,
}

impl ReviewArgs {
    fn local(self) -> LocalOptions {
        let untracked = match (self.untracked, self.no_untracked) {
            (true, _) => Some(true),
            (_, true) => Some(false),
            _ => None,
        };
        LocalOptions { base: self.base, range: self.range, untracked }
    }
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let pr = cli.command.as_ref().and_then(Command::pr).map(str::to_owned);
    let session = cli.command.as_ref().and_then(Command::session).map(str::to_owned);
    let waiting = matches!(cli.command, Some(Command::Review(_) | Command::Walkthrough(_)));
    let result = match cli.command {
        Some(Command::Start) => start(),
        Some(Command::Review(args)) => {
            let format = args.format;
            match args.pr.clone() {
                Some(url) => co_review(&url, format),
                None => review(args.local(), format),
            }
        }
        Some(Command::Draft(args)) => draft(args),
        Some(Command::Walkthrough(args)) => walkthrough(args),
        Some(Command::Reply { pr, session, thread, body }) => read_body(body).and_then(|body| {
            agent_call(|conn, cwd| {
                conn.reply(cwd, pr.as_deref(), session.as_deref(), &ThreadId::new(thread), &body).map_err(Into::into)
            })
        }),
        Some(Command::Resolve { pr, session, thread }) => agent_call(|conn, cwd| {
            conn.resolve(cwd, pr.as_deref(), session.as_deref(), &ThreadId::new(thread)).map_err(Into::into)
        }),
        Some(Command::AgentHelp) => {
            print!("{SKILL}");
            Ok(ExitCode::SUCCESS)
        }
        Some(Command::Update) => update(),
        Some(Command::App { headless }) => backend::run(&Paths::from_env(), headless),
        None => backend::run(&Paths::from_env(), false),
    };
    result.unwrap_or_else(|error| {
        let code = if error.chain().any(|e| e.is::<WalkthroughValidationError>()) { EXIT_USAGE } else { EXIT_ERROR };
        eprintln!("akshually: {error:#}{}", hint(&error, pr.as_deref(), session.as_deref(), waiting));
        ExitCode::from(code)
    })
}

/// What the agent can do about `error`, said after the app's own message, which states only the
/// fact; empty when there's nothing to add. `pr` is the command's `--pr`, `session` is `--session`,
/// and `waiting` says the command was `review` or `walkthrough`. Picked by the reply's `ErrorCode`,
/// never by its wording.
fn hint(error: &anyhow::Error, pr: Option<&str>, session: Option<&str>, waiting: bool) -> String {
    let code = error.chain().find_map(|e| match e.downcast_ref::<ClientError>() {
        Some(ClientError::App(reply)) => Some(reply.code),
        _ => None,
    });
    let wait_cmd = match (pr, session) {
        (Some(url), _) => format!("`akshually review --pr {url}`"),
        (None, Some(id)) => format!("`akshually walkthrough --session {id}`"),
        (None, None) => "`akshually review`".to_owned(),
    };
    match code {
        // `review` / `walkthrough` is refused as `Ended` only when there's nothing left to collect.
        Some(ErrorCode::Ended) if waiting => String::new(),
        Some(ErrorCode::Ended) => format!("; your next {wait_cmd} collects its outcome"),
        Some(ErrorCode::NoSession) if session.is_some() => String::new(),
        Some(ErrorCode::NoSession) => format!("; run {wait_cmd} first"),
        _ => String::new(),
    }
}

fn start() -> Result<ExitCode> {
    let cwd = std::env::current_dir().context("can't read the current directory")?;
    launch::connect_or_launch(&Paths::from_env())?.start(&cwd)?;
    println!("Session base recorded: `akshually review` will show only the changes made from now on.");
    Ok(ExitCode::SUCCESS)
}

fn review(local: LocalOptions, format: Format) -> Result<ExitCode> {
    let cwd = std::env::current_dir().context("can't read the current directory")?;
    // Printed and flushed before the app hears back, so the outcome is acknowledged only once
    // the agent can see it.
    let print = |o: &Outcome| print_outcome(o, None, format);
    launch::connect_or_launch(&Paths::from_env())?.review(&cwd, local, print)?;
    Ok(ExitCode::SUCCESS)
}

/// `review --pr`: the co-Reviewer hands its Drafts to the human and waits for the outcome.
fn co_review(url: &str, format: Format) -> Result<ExitCode> {
    launch::connect_or_launch(&Paths::from_env())?.co_review(url, |o| print_outcome(o, Some(url), format))?;
    Ok(ExitCode::SUCCESS)
}

fn draft(args: DraftArgs) -> Result<ExitCode> {
    let anchor = args.anchor();
    let body = read_body(args.body)?;
    let comment = NewComment::from_markdown(&body);
    let cwd = std::env::current_dir().context("can't read the current directory")?;
    let thread = launch::connect_or_launch(&Paths::from_env())?.draft(&cwd, args.pr.as_deref(), anchor, comment)?;
    println!("{thread}");
    Ok(ExitCode::SUCCESS)
}

fn walkthrough(args: WalkthroughArgs) -> Result<ExitCode> {
    let standalone = !args.review;
    let doc = match args.file {
        Some(source) => {
            let raw = read_walkthrough_source(&source)?;
            Some(validate_walkthrough_json(&raw, standalone)?)
        }
        None => None,
    };
    let cwd = std::env::current_dir().context("can't read the current directory")?;
    if args.review {
        let doc = doc.expect("clap requires FILE when --review is set");
        let id = launch::connect_or_launch(&Paths::from_env())?.attach_walkthrough(
            &cwd,
            args.pr.as_deref(),
            args.id.as_deref(),
            args.thread.as_deref(),
            doc,
        )?;
        println!("{id}");
    } else {
        let format = args.format;
        launch::connect_or_launch(&Paths::from_env())?
            .walkthrough(&cwd, args.session.as_deref(), doc, |o| print_outcome(o, None, format))?;
    }
    Ok(ExitCode::SUCCESS)
}

fn read_walkthrough_source(source: &str) -> Result<String> {
    match source {
        "-" => io::read_to_string(io::stdin()).context("can't read the Walkthrough from stdin"),
        path => std::fs::read_to_string(path).with_context(|| format!("can't read Walkthrough file `{path}`")),
    }
}

/// The markdown body of a `reply` or `draft`: `body` as given, or all of stdin when it is `-`.
fn read_body(body: String) -> Result<String> {
    match body.as_str() {
        "-" => io::read_to_string(io::stdin()).context("can't read the Comment from stdin"),
        _ => Ok(body),
    }
}

/// Prints what `review` received; `pr` is the Pull Request co-reviewed, if any.
fn print_outcome(outcome: &Outcome, pr: Option<&str>, format: Format) -> io::Result<()> {
    let text = match format {
        Format::Markdown => render::outcome_markdown(outcome, pr),
        Format::Json => format!("{}\n", serde_json::to_string(outcome).map_err(io::Error::other)?),
    };
    let mut stdout = io::stdout().lock();
    stdout.write_all(text.as_bytes())?;
    stdout.flush()
}

/// A call that acts on this branch's Session and returns at once, exiting 0 when it succeeds.
fn agent_call(f: impl FnOnce(Connection, &Path) -> Result<()>) -> Result<ExitCode> {
    let cwd = std::env::current_dir().context("can't read the current directory")?;
    f(launch::connect_or_launch(&Paths::from_env())?, &cwd)?;
    Ok(ExitCode::SUCCESS)
}

/// The running executable's real path, symlinks resolved: the install an update replaces, and
/// the binary a restart runs. Resolve it before any update, as Linux then names the replaced
/// binary "(deleted)".
fn install_path() -> Result<std::path::PathBuf> {
    current_exe().context("can't find the akshually binary")
}

/// `update`: installs the newest release this install is offered, then tells the running app,
/// if any. This binary is the old one, so it speaks the running app's protocol.
fn update() -> Result<ExitCode> {
    let updater = Updater::new(Releases::from_env(), install_path()?);
    let running = updater.running().clone();
    let Some(release) = updater.newer().context("can't look for a newer release of akshually")? else {
        println!("akshually {running} is up to date");
        return Ok(ExitCode::SUCCESS);
    };
    updater.install(&release).with_context(|| format!("can't update akshually to {}", release.version))?;
    let version = &release.version;
    // Never launches the app: only one already running needs telling.
    match ipc::connect(&Paths::from_env()) {
        Ok(app) => {
            // Best-effort: an app too old to understand still runs the old binary until restarted.
            let _ = app.update_installed(version);
            println!("updated akshually {running} → {version}; restart the app to use it");
        }
        Err(_) => println!("updated akshually {running} → {version}"),
    }
    println!("refresh your agent skill with `akshually agent-help`");
    Ok(ExitCode::SUCCESS)
}
