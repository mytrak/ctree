# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.6.0] - 2026-12-01
- Made branch argument optional for `ctree create`; when omitted,
  the worktree is created on a free placeholder branch

## [0.5.5] - 2026-11-30

- Fixed `ctree free` creating a new placeholder branch from
  the current HEAD instead of the default branch

## [0.5.4] - 2026-10-19

- Added a Rakefile for standard local build flow
- Improved the gem packaging

## [0.5.3] - 2026-10-12

- Added gemspec and dependencies
- Added file/volume size to log file
- Cleaned up the codebase

## [0.5.2] - 2026-10-06

- Added default-branch detection
- Fixed flakey specs

## [0.5.1] - 2026-10-01

- Improved rebase and update log messages
- Removed summary blocks from log file
- Fixed duplicate "copied ..." lines in log file
- Removed display of spinner for post rebase/update hooks
- Fixed sync exiting after rebase without running update
- Added errors from post rebase/update hooks in log file

## [0.5.0] - 2026-09-25

- Removed double action lines from log file
- Removed the boundary marker from appended log files
- Removed DEBUG: prefix from log file entries
- Changed --log-file to append to an existing file instead of overwriting it
- Removed switch and shell-init commands

## [0.4.0] - 2026-09-18

- Fixed spinner in free command log
- Removed confirmation prompt from free command
- Added log prefix support for domain command
- Added no-current option for list command
- Added sync command and post-rebase hooks
- Added CTREE_LOG_PREFIX env var
- Added log prefix config option

## [0.3.0] - 2026-09-10

- Added support for equals syntax for --config and --log-file
- Added an option to redirect command output to a log file
- Removed interactive prompts from log in non-interactive mode
- Added an option to run commands non-interactively

## [0.2.0] - 2026-08-20

- Prevented creation of duplicate volumes for shared volumes
- Changed how .ctree is created in the worktree (it is no longer copied from the source repo)
- Added an option to use a custom config file during worktree creation

## [0.1.0] - 2026-07-11

Initial commit.
