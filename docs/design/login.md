# Login

This document specifies what `python-uv-repository-login` does with its `credentials` input: the
`~/.netrc` entries it writes, the hostnames it writes them for, and what it prints. The logic is
`scripts/repository-login.sh`, run by the one step of `action.yml`.

Each normative statement carries a `<!-- claim: id -->` anchor, proven by the proofs in
`proofs/login.prova.lua`. The proofs run the script with `HOME` set to a scratch directory, so the
`~/.netrc` they read is one the proof made, and with fake `uv` and `python` binaries first on
`PATH` that record any call made to them.

The action writes `~/.netrc` only. It doesn't run `uv`: uv reads `~/.netrc` itself when it
resolves or publishes against one of the hosts.

## The step

<!-- claim: step-wired -->
`action.yml` runs `scripts/repository-login.sh` in one bash step and hands it `credentials`
through the `INPUT_CREDENTIALS` environment variable. The credentials are never interpolated into
the step's `run` line.

## Credentials are never echoed

<!-- claim: credentials-never-echoed -->
Nothing the action prints holds a username or a password from `credentials`, whether a mapping is
accepted or rejected: what it prints names only the registry and its hostname. No credential is
passed as an argument to another program, so none appears in a process listing or in what `uv` or
`python` are given.

<!-- claim: netrc-private -->
`~/.netrc` is readable and writable by its owner alone (mode `600`) before any credential is
written to it.

## The entries

<!-- claim: netrc-entries -->
Each line of `credentials` of the form `registry=user:password` appends one line to `~/.netrc`:
`machine HOST login USER password PASSWORD`, in the order given. The password is everything after
the first `:`, so it may itself hold `:` or `=`.

<!-- claim: hostname-mapping -->
The registry `pypi` maps to the host `upload.pypi.org`, and `testpypi` to `test.pypi.org`. Any
other registry is used as the host as written.

<!-- claim: malformed-skipped -->
A blank line, or a line with nothing before or after its first `=` (including a line with no `=`),
is skipped silently. A line whose username or password is empty is skipped with a warning naming
its registry. Neither stops the lines after it from being written.

<!-- claim: no-credentials-fails -->
When `credentials` is empty, the step fails with `Error: No credentials provided` and writes no
entry.

## An existing ~/.netrc

<!-- claim: existing-netrc-kept -->
When `~/.netrc` already exists, the action copies it to `~/.netrc.backup` first, then appends to
it: the entries already there are kept.

## Known gaps

These describe the action as it is today; they are not guarantees, and changing them is a change of
behaviour for its own pull request.

- Running the action twice in one job appends the same entries twice, and the second run's backup
  holds the first run's entries.
