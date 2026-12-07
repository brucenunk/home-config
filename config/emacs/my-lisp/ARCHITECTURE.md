# my-lisp Architecture Reference

Read before changing task packages, module boundaries, or task identity. Coding conventions and review guardrails remain in `AGENTS.md`.

## Module Map

Configuration is authored in `../my-emacs.org` and tangled by Nix into ordinary startup files and `my-emacs-modules/`. This directory owns handwritten implementations, never generated package declarations. ERT suites are in `../tests/`.

| Configuration library | Purpose |
|-----------------------|---------|
| `my-agent-shell.el` | Reference actions, transcript paths, quoting and GC predicates. |
| `my-agent-shell-notifications.el` | Audio provider and waiting-session tracking; Org owns its settings and registration. |
| `agent-shell-compose.el`, `agent-shell-compose-block-edit.el` | Reusable composer markup and separate source editing; retain their genuine cross-package deferred gates. |
| `my-completion.el` | Project annotations and Cape completion helpers. |
| `my-editing.el` | Stale-file policy, prose wrapping, Org and Markdown presentation functions. |
| `my-ui.el` | Theme/font helpers and writing-view effects. |
| `my-modeline.el` | Mode-line formatting and cached local repository context. |
| `my-denote.el` | Note startup, first-save integration and deferred follow-up auto-refresh advice. |
| `my-languages.el`, `my-shells.el`, `my-remote.el` | Eglot, deferred shell PATH and remote inventory/connection helpers. |
| `my-excali.el`, `my-org-excali.el` | Drawing implementation and deferred Org/exporter integration. |
| `my-denote-task.el` | Follow-up root and file predicate for task-only auto-refresh. |

```text
my-denote.el ── recognizes follow-up files through ──► my-denote-task.el
```

## Boundaries

- The project switch menu routes by checkout root. Its worktree submenu chooses what to open (Dired or a new agent shell) after Git succeeds; the Git helper only creates the worktree and returns its directory.
- Follow-ups are ordinary unsigned or legacy signed Denote Org files under `~/work/docs/tasks/`, with optional subdirectories. Regular notes default to Org under `~/work/docs/`. Existing notes, signatures, metadata and dependency text are not migrated or treated as lifecycle state.
- Native Denote/Dired own file browsing, links, and mutations. There are no custom indexes, persisted filters, status transitions, dependency enforcement, or automatic note maintenance. Agents use supplied snapshots without locating inaccessible originals.
- Document-wide Denote configuration lives in `my-emacs.org`, generating `my-emacs-denote.el`. Note startup, deferred naming, and task-only auto-refresh implementation live in `my-denote.el`. `my-denote-task.el` recognizes the follow-up root independently of the broader Denote directory. Retain the existing refresh/debounce behavior for externally edited follow-up notes.

## Placement Guide

- Follow-up root and file identity → `my-denote-task.el`
- Project frame routing and worktree actions → `my-project-frames.el`
- Git worktree creation → `my-project-worktree.el`
- Package configuration, bindings, links and file auto-revert policy → `my-emacs.org`
- Denote startup and auto-revert implementation → `my-denote.el`

Prefer removing unused helpers over compatibility layers. New packages or state owners require a genuine boundary or second supported use. Private helpers are not cross-module APIs.
