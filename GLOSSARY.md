# Akshually

A code review tool that keeps a human in the loop. A human and an agent review a Changeset together, or one of them answers the other's review. The Changeset comes either from the agent's local work or from a Pull Request on a Forge.

## Reviewing

**Review**:
The act of examining one Changeset, whatever its Source, usually ending in a Verdict.
_Avoid_: Code review session, inspection

**Changeset**:
The set of changes under Review, shown as a diff against a base.
_Avoid_: Diff, patch, PR (a PR is one possible Source of a Changeset)

**Diff layout**:
How the Window shows every Changeset's old and new lines: stacked in one column, or side by side. One for the whole Window, kept across restarts.
_Avoid_: Diff mode, view (a Changeset view is which Changeset is shown, not how)

**Rendered view**:
A markdown file of a Changeset shown as rendered text over the diff, its changed lines tinted. Line Threads are not shown in it; whole-file Threads still appear under the file header.
_Avoid_: Preview

**Search**:
Finding text in the code of the Changeset a Session shows, moving from one match to the next. It does not look in Threads.
_Avoid_: Find, filter

**Window**:
The one app window: it shows one Session at a time, with one Diff layout for all of them. With no Session open, it says how to start a Review.
_Avoid_: Screen, app

**Window state**:
One situation the Window can be in as a whole: no Session open, or a Session of one kind at one point (whose Turn it is, ended or not, a dialog or a bar showing). What one part shows (a Thread, a line, a file) is not a Window state.
_Avoid_: Page, screen, view

**Session base**:
A snapshot of the working tree taken before an agent starts, so its Changeset can exclude work that was already there.
_Avoid_: Checkpoint, baseline

**Source**:
Where a Changeset comes from: local work in a repository, or a Pull Request on a Forge.
_Avoid_: Provider, backend

**Forge**:
A hosted code platform with pull/merge requests: GitHub or GitLab.
_Avoid_: Remote, host, provider

**Pull Request**:
A Forge's request to merge a branch; GitLab's merge requests are called Pull Requests here too.
_Avoid_: MR, merge request (except when quoting GitLab)

**Stack**:
An ordered run of open Pull Requests in one repository, each asking to merge into the branch of the one below it. It is always a line: where two Pull Requests sit on the same one, the Stack stops below them. A Pull Request on its own is a Stack of one.
_Avoid_: Stacked PRs, stacked diff (stacked is a Diff layout), chain, series

**Member**:
A Pull Request of a Stack, as its Session holds it: with its own Changeset, Threads, Drafts, Verdict and Publish. A Member Published takes no more Drafts. One that was merged, closed or retargeted away leaves the Stack, and stays in the Session while it holds Drafts or was Published there. The Session ends by itself once every Member is Published or has left with no Drafts, if at least one was Published; one that left with Drafts keeps it open. A Pull Request opened next to a Stack that has a Session joins that Session, unless it has a Session of its own.
_Avoid_: Stack item, layer

**Stack Changeset**:
Everything a Stack changes, from below its bottom Pull Request to the top of its last, shown as one Changeset. For reading only: it has no Threads, and a Stack of one has none. A Forge may cut it short (GitHub lists at most 300 files of a comparison), which the Window says.
_Avoid_: Combined diff, full Changeset (that is a view of one Review)

**Verdict**:
The final outcome of a Review, which ends it, unlike a Round: approve, request changes, or feedback on a Pull Request; only approve for an agent's local work.
_Avoid_: Reject, decision, status, "comment" (GitLab and GitHub's name for feedback)

**Publish**:
Sending the human's finished Review, meaning the kept Drafts and the Verdict, to a Forge as a single review.
_Avoid_: Post, push, sync

## Participants

**Author**:
The side whose Changeset is under Review and who answers Threads; an agent when it asks for review of its own local work.
_Avoid_: Developer, submitter

**Reviewer**:
The side raising Threads and giving the Verdict. The human is always a Reviewer, and an agent can be a co-Reviewer.
_Avoid_: Approver, critic

**Session**:
One continuous sitting between the human and at most one agent: the Review of one Changeset of local work, the Reviews of the Pull Requests of one Stack, or a standalone Walkthrough. It spans every Round until the human closes it. Several Sessions can run at once.
_Avoid_: Tab, window, conversation

**Turn**:
Whose move a Session is waiting on: the human's or the agent's. A Session that becomes the human's Turn needs attention.
_Avoid_: State, status

**Ending**:
How a Session ended: Approved (the Verdict on local work), Abandoned, Published (at least one Pull Request of its Stack was), or Closed (a co-review of local work or a standalone Walkthrough, neither of which has a Verdict). The agent's next blocking call receives it as its outcome; a Round never ends a Session.
_Avoid_: Result, end state

**Abandoned**:
The outcome of a Session the human closes without a Verdict while an agent is its Author; the agent is told to stop. Closing a co-review of local work or a standalone Walkthrough is a normal end (`Closed`), not Abandoned.
_Avoid_: Rejected, cancelled

## Conversation

**Round**:
One batch of feedback handed between the human and the agent in one go. It does not end the Review.
_Avoid_: Pass, iteration, submission

**Thread**:
A conversation anchored to one place in a Changeset or a Walkthrough, which persists across Rounds until it is Resolved. Walkthrough Threads stay between the human and the agent and are never Published.
_Avoid_: Note, discussion

**Comment**:
A single message inside a Thread.
_Avoid_: Remark, annotation

**Draft**:
A Comment not yet Published to a Forge, whether the human or a co-Reviewer agent wrote it; only the human can keep it for Publish. The human can edit or discard their own Drafts until a Round carries them or they are Published.
_Avoid_: Suggestion, pending comment

**Anchor**:
Where a Thread is attached: a line range on the old or new side of a file, a whole file, the Review as a whole, a Walkthrough, a Step, or a line range in a Step's code.
_Avoid_: Position, location

**General Thread**:
A Thread anchored to the Review as a whole, so it has no file or line in the diff; the Window shows them together above the diff.
_Avoid_: Review-wide comment, global comment

**Outdated**:
The state of a Thread or a Step's code pointer whose referenced code moved or no longer exists; it still shows the excerpt it was written against.
_Avoid_: Stale, orphaned

**Resolved**:
The state of a Thread that either party has marked as dealt with; it can be reopened.
_Avoid_: Closed, done

## Walkthroughs

**Walkthrough**:
A guided explanation of a Changeset, part of a Changeset, or a concept in a repository, composed of ordered Steps. A Review Session can hold several Walkthroughs; a standalone Walkthrough Session holds one.
_Avoid_: Tour, guide, explanation

**Step**:
One ordered stop in a Walkthrough, pairing prose with focused code pointers to repository files or Changeset diff hunks.
_Avoid_: Slide, section, card, block

## The app

**Akshually**:
The app's name, as people read it: the window title, notifications, the macOS bundle (`Akshually.app`), prose. The command is `akshually`, in lower case: the binary, what agents run, the name of the launcher entry and the icon.
_Avoid_: akshually (in prose, where the word names the app rather than the command)

**Release**:
A published version of Akshually on GitHub Releases, with an asset per platform and a `SHA256SUMS`. A Release whose version has a pre-release part (`0.1.0-rc.1`) is a pre-release.
_Avoid_: Version (a Release has one), build

**Update**:
Replacing Akshually's own install with a newer Release, from the app's update notice or `akshually update`. The app then offers Restart, which relaunches it into the Update; Sessions survive it, a waiting agent's `review` call doesn't.
_Avoid_: Upgrade, self-install
