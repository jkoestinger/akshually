defmodule Akshually.WalkthroughTest do
  use Akshually.DataCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()

    TestRepo.write!(
      repo,
      "lib/auth.ex",
      """
      defmodule Auth do
        def verify(token) do
          token != ""
        end
      end
      """
    )

    {:ok, repo: repo}
  end

  describe "opening a standalone Walkthrough Session" do
    test "persists a Walkthrough Session, Walkthrough, and ordered Steps with captured excerpts",
         %{
           repo: repo
         } do
      doc = %{
        "title" => "Authentication flow",
        "summary" => "Explains how incoming tokens are verified.",
        "steps" => [
          %{
            "title" => "Overview",
            "body" => "How requests are verified."
          },
          %{
            "id" => "verify-token",
            "title" => "Token check",
            "body" => "Checks the token is non-empty.",
            "pointers" => [
              %{
                "kind" => "file",
                "path" => "lib/auth.ex",
                "start_line" => 2,
                "end_line" => 4,
                "caption" => "Verification entry point"
              }
            ]
          }
        ]
      }

      assert {:ok, {session, walkthrough}} = Reviewing.open_walkthrough(repo, doc)

      assert session.source == :walkthrough
      assert session.repo == repo
      assert session.branch == "main"
      assert session.title == "Authentication flow"
      assert Reviewing.name(session) == "Authentication flow"
      assert Reviewing.turn(session) == :human
      assert Reviewing.outcome(session) == nil

      assert walkthrough.title == "Authentication flow"
      assert walkthrough.summary == "Explains how incoming tokens are verified."
      assert walkthrough.number == 1

      loaded = Reviewing.walkthrough(session)
      assert loaded.id == walkthrough.id
      assert loaded.summary == "Explains how incoming tokens are verified."
      assert [step1, step2] = loaded.steps

      assert step1.position == 1
      assert step1.step_id == "step-1"
      assert step1.title == "Overview"
      assert step1.body == "How requests are verified."
      assert step1.pointers == []
      assert step1.visited == false

      assert step2.position == 2
      assert step2.step_id == "verify-token"
      assert step2.title == "Token check"
      assert [pointer] = step2.pointers
      assert pointer["kind"] == "file"
      assert pointer["path"] == "lib/auth.ex"
      assert pointer["start_line"] == 2
      assert pointer["end_line"] == 4
      assert pointer["caption"] == "Verification entry point"
      assert pointer["excerpt"] == "  def verify(token) do\n    token != \"\"\n  end"
    end

    test "coexists with other standalone Walkthroughs and a branch Review Session", %{repo: repo} do
      {:ok, review_session} = Reviewing.request_review(repo)

      {:ok, {wt1, _}} =
        Reviewing.open_walkthrough(repo, %{
          "title" => "Auth flow",
          "steps" => [%{"title" => "Step 1", "body" => "Auth"}]
        })

      {:ok, {wt2, _}} =
        Reviewing.open_walkthrough(repo, %{
          "title" => "Queue worker",
          "steps" => [%{"title" => "Step 1", "body" => "Queues"}]
        })

      assert Enum.uniq([review_session.id, wt1.id, wt2.id]) |> length() == 3

      # Requesting review again still finds the branch's Review Session, not a Walkthrough.
      {:ok, review_again} = Reviewing.request_review(repo)
      assert review_again.id == review_session.id

      listed_ids = Reviewing.list_sessions!() |> Enum.map(& &1.id)
      assert review_session.id in listed_ids
      assert wt1.id in listed_ids
      assert wt2.id in listed_ids
    end

    test "rejects invalid Walkthrough documents", %{repo: repo} do
      assert {:error, _} = Reviewing.open_walkthrough(repo, %{"title" => "", "steps" => []})

      assert {:error, _} =
               Reviewing.open_walkthrough(repo, %{"title" => "No steps", "steps" => []})

      assert {:error, _} =
               Reviewing.open_walkthrough(repo, %{
                 "title" => "Dup IDs",
                 "steps" => [
                   %{"id" => "intro", "title" => "One", "body" => "a"},
                   %{"id" => "intro", "title" => "Two", "body" => "b"}
                 ]
               })

      assert {:error, _} =
               Reviewing.open_walkthrough(repo, %{
                 "title" => "Bad lines",
                 "steps" => [
                   %{
                     "title" => "One",
                     "body" => "a",
                     "pointers" => [
                       %{
                         "kind" => "file",
                         "path" => "lib/auth.ex",
                         "start_line" => 0,
                         "end_line" => 2
                       }
                     ]
                   }
                 ]
               })

      assert {:error, _} =
               Reviewing.open_walkthrough(repo, %{
                 "title" => "Path traversal",
                 "steps" => [
                   %{
                     "title" => "One",
                     "body" => "a",
                     "pointers" => [
                       %{
                         "kind" => "file",
                         "path" => "../etc/passwd",
                         "start_line" => 1,
                         "end_line" => 1
                       }
                     ]
                   }
                 ]
               })

      assert {:error, msg} =
               Reviewing.open_walkthrough(repo, %{
                 "title" => "Bad summary",
                 "summary" => 123,
                 "steps" => [%{"title" => "One", "body" => "a"}]
               })

      assert is_binary(msg) and msg =~ "summary"

      assert {:error, _} =
               Reviewing.open_walkthrough(repo, %{
                 "title" => "Diff in standalone",
                 "steps" => [
                   %{
                     "title" => "One",
                     "body" => "a",
                     "pointers" => [
                       %{
                         "kind" => "diff",
                         "path" => "lib/auth.ex",
                         "start_line" => 1,
                         "end_line" => 2
                       }
                     ]
                   }
                 ]
               })
    end

    test "auto-generated step IDs skip collisions with explicit Step IDs", %{repo: repo} do
      doc = %{
        "title" => "ID collision",
        "steps" => [
          %{"title" => "Auto first", "body" => "No explicit id"},
          %{"id" => "step-1", "title" => "Explicit step-1", "body" => "Claims step-1"}
        ]
      }

      assert {:ok, {session, _walkthrough}} = Reviewing.open_walkthrough(repo, doc)

      assert Enum.map(Reviewing.walkthrough(session).steps, & &1.step_id) == ["step-2", "step-1"]
    end
  end

  describe "closing, acknowledging, and visiting Steps" do
    test "closing a standalone Walkthrough ends as Closed and approving is refused", %{repo: repo} do
      {:ok, {session, _walkthrough}} =
        Reviewing.open_walkthrough(repo, %{
          "title" => "Auth flow",
          "steps" => [%{"title" => "Step 1", "body" => "Body"}]
        })

      assert {:error, _} = Reviewing.approve(session)

      {:ok, closed} = Reviewing.abandon(session)
      assert Reviewing.outcome(closed) == :closed
    end

    test "acknowledging a standalone Walkthrough leaves the branch's Session base intact", %{
      repo: repo
    } do
      :ok = Reviewing.start(repo)
      {:ok, review_session} = Reviewing.request_review(repo)
      assert Reviewing.session_base?(review_session)

      {:ok, {wt_session, _}} =
        Reviewing.open_walkthrough(repo, %{
          "title" => "Auth flow",
          "steps" => [%{"title" => "Step 1", "body" => "Body"}]
        })

      {:ok, closed} = Reviewing.abandon(wt_session)
      {:ok, _acked} = Reviewing.acknowledge(closed)

      assert Reviewing.session_base?(review_session)
    end

    test "marking a Step visited persists its visited state", %{repo: repo} do
      {:ok, {session, _}} =
        Reviewing.open_walkthrough(repo, %{
          "title" => "Auth flow",
          "steps" => [
            %{"title" => "One", "body" => "a"},
            %{"title" => "Two", "body" => "b"}
          ]
        })

      [step1, step2] = Reviewing.walkthrough(session).steps
      refute step1.visited
      refute step2.visited

      {:ok, visited} = Reviewing.mark_step_visited(step1)
      assert visited.visited

      [reloaded1, reloaded2] = Reviewing.walkthrough(session).steps
      assert reloaded1.visited
      refute reloaded2.visited
    end
  end

  describe "resolving live file code pointers" do
    test "reads live lines with syntax highlighting, target range, and expandable context", %{
      repo: repo
    } do
      lines = Enum.map_join(1..20, "\n", &"line_#{&1}()") <> "\n"
      TestRepo.write!(repo, "lib/long.ex", lines)

      {:ok, {session, _}} =
        Reviewing.open_walkthrough(repo, %{
          "title" => "Long file",
          "steps" => [
            %{
              "title" => "Middle",
              "body" => "Focus on 10..12.",
              "pointers" => [
                %{"kind" => "file", "path" => "lib/long.ex", "start_line" => 10, "end_line" => 12}
              ]
            }
          ]
        })

      [step] = Reviewing.walkthrough(session).steps
      [pointer] = step.pointers

      resolved = Reviewing.resolve_pointer(session, pointer, context_above: 2, context_below: 2)
      refute resolved.outdated?
      assert resolved.from_line == 8
      assert resolved.to_line == 14
      assert resolved.can_expand_above?
      assert resolved.can_expand_below?

      target_numbers = resolved.lines |> Enum.filter(& &1.target?) |> Enum.map(& &1.number)
      assert target_numbers == [10, 11, 12]

      expanded = Reviewing.resolve_pointer(session, pointer, context_above: 20, context_below: 20)
      assert expanded.from_line == 1
      assert expanded.to_line == 20
      refute expanded.can_expand_above?
      refute expanded.can_expand_below?
    end

    test "falls back to Outdated with captured excerpt when the file is removed", %{repo: repo} do
      {:ok, {session, _}} =
        Reviewing.open_walkthrough(repo, %{
          "title" => "Auth flow",
          "steps" => [
            %{
              "title" => "Verify",
              "body" => "Check token.",
              "pointers" => [
                %{"kind" => "file", "path" => "lib/auth.ex", "start_line" => 2, "end_line" => 4}
              ]
            }
          ]
        })

      File.rm!(Path.join(repo, "lib/auth.ex"))

      [step] = Reviewing.walkthrough(session).steps
      [pointer] = step.pointers

      resolved = Reviewing.resolve_pointer(session, pointer)
      assert resolved.outdated?
      assert resolved.excerpt =~ "def verify(token) do"
    end

    test "rejects symlinks resolving outside the repository root", %{repo: repo} do
      outside_dir =
        Path.join(System.tmp_dir!(), "akshually_symlink_#{System.unique_integer([:positive])}")

      File.mkdir_p!(outside_dir)
      on_exit(fn -> File.rm_rf!(outside_dir) end)

      secret_path = Path.join(outside_dir, "secret.txt")
      File.write!(secret_path, "top secret line 1\ntop secret line 2\n")
      File.ln_s!(secret_path, Path.join(repo, "escape.txt"))

      {:ok, {session, _}} =
        Reviewing.open_walkthrough(repo, %{
          "title" => "Symlink check",
          "steps" => [
            %{
              "title" => "Escape",
              "body" => "Points at symlink.",
              "pointers" => [
                %{"kind" => "file", "path" => "escape.txt", "start_line" => 1, "end_line" => 2}
              ]
            }
          ]
        })

      [step] = Reviewing.walkthrough(session).steps
      [pointer] = step.pointers

      assert pointer["excerpt"] == nil
      resolved = Reviewing.resolve_pointer(session, pointer)
      assert resolved.outdated?
      assert resolved.excerpt == ""
      assert resolved.lines == []
    end

    test "treats failed excerpt capture and changed blank lines as Outdated, while keeping unchanged blank lines valid",
         %{repo: repo} do
      TestRepo.write!(repo, "lib/blank.ex", "a\n\nb\n")

      {:ok, {session, _}} =
        Reviewing.open_walkthrough(repo, %{
          "title" => "Empty excerpts",
          "steps" => [
            %{
              "title" => "Pointers",
              "body" => "Check missing and blank.",
              "pointers" => [
                %{
                  "kind" => "file",
                  "path" => "lib/missing.ex",
                  "start_line" => 1,
                  "end_line" => 1
                },
                %{"kind" => "file", "path" => "lib/blank.ex", "start_line" => 2, "end_line" => 2}
              ]
            }
          ]
        })

      [step] = Reviewing.walkthrough(session).steps
      [missing_ptr, blank_ptr] = step.pointers

      assert missing_ptr["excerpt"] == nil
      assert blank_ptr["excerpt"] == ""

      # Even if the missing file appears later, failed initial capture remains Outdated.
      TestRepo.write!(repo, "lib/missing.ex", "appeared later\n")
      assert Reviewing.resolve_pointer(session, missing_ptr).outdated?

      # Genuinely blank line still matches when unchanged.
      refute Reviewing.resolve_pointer(session, blank_ptr).outdated?

      # Editing the blank line to non-empty text marks the pointer Outdated.
      TestRepo.write!(repo, "lib/blank.ex", "a\nnow_non_empty\nb\n")
      assert Reviewing.resolve_pointer(session, blank_ptr).outdated?
    end

    test "treats cyclic symlinks inside the repository as Outdated without hanging", %{repo: repo} do
      File.ln_s!("b.ex", Path.join(repo, "a.ex"))
      File.ln_s!("a.ex", Path.join(repo, "b.ex"))

      {:ok, {session, _}} =
        Reviewing.open_walkthrough(repo, %{
          "title" => "Cyclic symlink",
          "steps" => [
            %{
              "title" => "Loop",
              "body" => "Points at a symlink cycle.",
              "pointers" => [
                %{"kind" => "file", "path" => "a.ex", "start_line" => 1, "end_line" => 1}
              ]
            }
          ]
        })

      [step] = Reviewing.walkthrough(session).steps
      [pointer] = step.pointers

      resolved = Reviewing.resolve_pointer(session, pointer)
      assert resolved.outdated?
      assert resolved.lines == []
    end

    test "counts lines accurately for files with and without a trailing newline", %{repo: repo} do
      TestRepo.write!(repo, "lib/with_nl.ex", "first()\nsecond()\n")
      TestRepo.write!(repo, "lib/no_nl.ex", "first()\nsecond()")

      {:ok, {session, _}} =
        Reviewing.open_walkthrough(repo, %{
          "title" => "Trailing newlines",
          "steps" => [
            %{
              "title" => "Newlines",
              "body" => "Checks exact line counts.",
              "pointers" => [
                %{
                  "kind" => "file",
                  "path" => "lib/with_nl.ex",
                  "start_line" => 1,
                  "end_line" => 2
                },
                %{
                  "kind" => "file",
                  "path" => "lib/with_nl.ex",
                  "start_line" => 3,
                  "end_line" => 3
                },
                %{"kind" => "file", "path" => "lib/no_nl.ex", "start_line" => 1, "end_line" => 2}
              ]
            }
          ]
        })

      [step] = Reviewing.walkthrough(session).steps
      [with_nl_ptr, past_eof_ptr, no_nl_ptr] = step.pointers

      assert with_nl_ptr["excerpt"] == "first()\nsecond()"
      assert past_eof_ptr["excerpt"] == nil
      assert no_nl_ptr["excerpt"] == "first()\nsecond()"

      resolved_with_nl = Reviewing.resolve_pointer(session, with_nl_ptr)
      refute resolved_with_nl.outdated?
      assert resolved_with_nl.total_lines == 2
      assert resolved_with_nl.to_line == 2

      assert Reviewing.resolve_pointer(session, past_eof_ptr).outdated?

      resolved_no_nl = Reviewing.resolve_pointer(session, no_nl_ptr)
      refute resolved_no_nl.outdated?
      assert resolved_no_nl.total_lines == 2
      assert resolved_no_nl.to_line == 2
    end
  end
end
