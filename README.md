# macos-safe-cleanup

One bash script for one macOS user account. It removes user caches, old logs and
old temp files to free disk space. The default mode is a dry run, which only
lists what it would remove. Nothing is removed without `--apply`.

The script cleans only the home folder of the user who runs it and the temp
folder of the user (`$TMPDIR`). It refuses to run as root. It never removes
bookmarks, passwords, keychains, browser profiles or user files, even if the
settings ask for it. It does not follow symbolic links, does not empty the
Trash and does not change application settings.

Status: not tested on a real Mac (static checks and synthetic fixtures only).

## Files

    macos-safe-cleanup.sh        the script
    conf/cleanup.conf.example    example settings
    fixtures/                    synthetic home folder and temp folder
    samples/sample-log.txt       sample log made from the fixtures
    tests/fixture.bats           fixture tests
    tests/stubs/                 stubs of macOS commands for the tests on Linux
    runbook.txt                  runbook

## Usage

    ./macos-safe-cleanup.sh                                   # dry run, safe level
    ./macos-safe-cleanup.sh --apply                           # remove the listed items
    ./macos-safe-cleanup.sh --level broad                     # dry run, broad level
    ./macos-safe-cleanup.sh --apply --level broad --config conf/cleanup.conf.example

Safe level: `~/Library/Caches/*` (except the deny list and the developer
caches), log files in `~/Library/Logs` older than OLD_DAYS, temp files in
`$TMPDIR` older than TEMP_DAYS that the user owns, and EXTRA_SAFE_PATHS.
Broad level adds `~/Library/Caches/Homebrew`, `~/Library/Caches/pip`,
`~/.npm/_cacache`, `~/Library/Developer/Xcode/DerivedData`, all log files, and
EXTRA_BROAD_PATHS.

Each run writes `cleanup-log.txt` (or the file given with `--log`) and shows it
on the screen. Each item has an action: WOULD REMOVE, REMOVED, SKIPPED, KEPT or
FAILED.

Exit codes: 0 completed, 2 bad input or settings, refused path, or root,
3 at least one removal failed in `--apply` mode.

## Checks

    shellcheck -S warning macos-safe-cleanup.sh tests/stubs/*
    bash -n macos-safe-cleanup.sh
    bats tests/fixture.bats

Licence: MIT. See LICENSE.
