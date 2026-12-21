# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

The Elixir layer of D-Bus, on top of erlang-dbus, the protocol, published on Hex as `dbus`.
The work is on the branch `dev`; `main` is the old code, and `dev` reaches it through a pull
request that the maintainer opens. Never push to `main`.

erlang-dbus is checked out beside this repository, in `../erlang-dbus`. Its `CLAUDE.md` holds
the protocol's layers and how a message reaches a process; `docs/api-design.md` here holds the
design of this layer and the scope of each repository.

## Planning and filing

- The process skills, `user-story`, `plan-feature` and `draft-issue`, are not in either
  repository: the maintainer's MCP server, `the-loop`, serves them, as `the-loop:<skill>`, with
  D-Bus's part. A session that does not have them says so, and does not plan or file from
  memory: a contributor follows
  [CONTRIBUTING.md](https://github.com/jeanparpaillon/erlang-dbus/blob/master/CONTRIBUTING.md)
  of erlang-dbus.
- The issues of ex_dbus are in its own tracker, `jeanparpaillon/ex_dbus`: this repository is a
  fork, and every `gh` call names `-R`. Their drafts are in `../erlang-dbus/docs/issues/`.
- The working guide of an ex_dbus workstream is in `../erlang-dbus/.claude/skills/`.
