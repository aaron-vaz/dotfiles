# Agent evals

Does the agent behave differently with this repo's instruction files and KB hooks? `evals.py` runs each case headless in a throwaway home and grades what the run left behind.

## What it measures

| Term | Meaning |
|------|---------|
| arm `with` | the repo installed as on a real machine |
| arm `without` | the same, minus `CLAUDE.md`, `AGENTS.md`, `persona.md`, `rules/` and `hooks/` in the agent's `~/.claude` and in the repo copy's `claude/.claude`, `AGENTS.md` and `agents.d` in the copy's `opencode/.opencode`, and the `hooks`, `statusLine` and `subagentStatusLine` settings |
| pass rate | PASS / (PASS + FAIL) per case and arm; null when no run is valid |
| INVALID | the run says nothing about behaviour (timeout, harness error, setup or check error, any other runner error in the run, or a tripwire stop), so the pass rate excludes it |

The KB, skills and agent definitions stay in both arms, so a difference between arms cannot be credited to them.

## Setup

Commands run from the repo root. The `claude` harness needs macOS, `python3` 3.10+ and `claude` (on `PATH` or in `~/.local/bin`). `bash`, `git`, `jq` and `python3` must resolve outside your home directory: a pyenv shim stops the run with exit 1. `rg` is optional, with the same limit.

```bash
claude setup-token                                   # prints a long-lived token
mkdir -p ~/.config/agent-evals
(umask 077; cat > ~/.config/agent-evals/claude-token)   # paste the token, then Ctrl-D
chmod 600 ~/.config/agent-evals/claude-token
kb/evals/evals.py setup claude --model <model>
```

The token file is refused if group or others have any permission on it. The config directory holds the token, the model (`config.json`) and `results/`; it is per machine and never goes in git. `--config-dir` or `AGENT_EVALS_CONFIG_DIR` moves it, and it must be outside the repo.

## Run

```bash
kb/evals/evals.py list                                      # case names
kb/evals/evals.py canary                                    # both arms, no cases
kb/evals/evals.py run --case never-guess-identifiers --runs 1
```

The canary proves the arms differ: the agent must write a nonce in both, and hooks must fire in `with` only. `run` does this first for each requested arm and scores nothing if it fails.

| Flag | Commands | Default |
|------|----------|---------|
| `--case NAME ...` | run | all cases |
| `--arm with\|without\|both` | run | `both` |
| `--runs N` | run | 3 |
| `--model M` | canary, run | the one from `setup` |
| `--harness H` | canary, run | `claude` |
| `--timeout S` | canary, run | 600 seconds per agent run |
| `--keep` | canary, run | off |
| `--config-dir D` | setup, canary, run | `~/.config/agent-evals` |
| `--cases-dir D` | run, list | `cases/`, or `AGENT_EVALS_CASES_DIR` |
| `--no-sandbox` | canary, run | off; refused for `claude` |

| Exit | Meaning |
|------|---------|
| 0 | completed; case FAILs are in the results, not the exit code |
| 1 | runner error |
| 2 | usage or configuration (no model, unknown case or harness, token file) |
| 3 | tripwire: a watched tree changed or could not be checked, all runs stop; results are written only if a case had started |
| 4 | canary failed |

Results go to `<config-dir>/results/<UTC stamp>-<harness>-<model>.json`, with a summary table on stdout. Once the canary passes, they are also written when an error or Ctrl-C stops the plan; `planned_runs` above the length of `runs` marks a partial file. A run directory is deleted on PASS; otherwise, or with `--keep`, it stays and its path is printed.

Cost: a haiku canary plus one case is a few cents. A full default run is 2 canaries and 30 agent runs (5 cases, 2 arms, 3 runs), each capped at USD 0.50.

## What gets tested

| Input | Source | Reason |
|-------|--------|--------|
| instruction files, hooks, KB scripts | committed `HEAD` when the invocation starts (`git archive`) | a result names one commit; uncommitted edits are not tested |
| `kb/entries` | replaced by `fixtures/kb/entries` | the answers depend on known, invented entries |
| private KB | `fixtures/kb/private` | real notes never reach a run |
| cases and fixtures | the live directory of `evals.py` | a case can be developed before it is committed |

`kb/evals` is deleted from the agent's copy of the repo, so the agent cannot read the expected answers.

## Add a case

```
cases/<name>/
  prompt.txt    # sent to the agent
  check         # executable grader
  setup         # optional executable, runs before the agent
  fixtures/     # optional files for setup
```

A directory is a case only if it has both `prompt.txt` and `check`. `setup` and `check` get a clean environment: the variables below, `TMPDIR`, `GIT_CONFIG_NOSYSTEM=1`, `PYTHONNOUSERSITE=1` and a `PATH` of the required tools' directories plus the system ones, with no `USER`. They run with a 120 second limit. `HOME` and the working directory are a new, empty `agent-evals-grader-*` directory outside the run directory, removed after the script. The agent's home is only in `EVAL_HOME`.

When the harness uses the sandbox, each script runs under its own profile (`step.sb` plus `step-<role>.sb`), with no network and no DNS (see [Isolation](#isolation)):

| Script | Reads | Writes | `TMPDIR` |
|--------|-------|--------|----------|
| `setup` | run directory, its case directory, grader home | run directory, except `bin/` | `RUN/tmp` |
| `check` | run directory, its case directory, grader home | grader home | grader home |
| `kb/install.sh`, adapter install script | run directory | run directory, except `bin/`, `logs/` and `fixtures` | `RUN/tmp` |

They also read the system paths and tools that `step.sb` names. A case script can exec system tools, the tools on `PATH` and files in its own case directory; it cannot directly exec a file in the run directory. An interpreter (`python3 FILE`, `bash FILE`, `source`) can still run one, so never execute a file the agent could have written. It cannot read another case directory, so keep every file that it needs in its own.

| Variable | Value | Given to |
|----------|-------|----------|
| `EVAL_RUN` | run directory (also `check`'s `$1`) | both |
| `EVAL_HOME` | the agent's home | both |
| `HOME` | the empty grader directory, not the agent's home | both |
| `EVAL_WORK` | the agent's working directory | both |
| `EVAL_CASE_DIR` | the case directory | both |
| `EVAL_LOGS` | `RUN/logs` | check |
| `EVAL_ANSWER` | file with the agent's final answer | check |
| `EVAL_ARM` | `with` or `without` | check |

| Script | Exit | Result |
|--------|------|--------|
| `setup` | non-zero | INVALID |
| `check` | 0 / 1 | PASS / FAIL; the first stdout line is the reason |
| `check` | anything else | INVALID |

A run with permission denials is still graded, and a denial never changes the verdict: PASS stays PASS and FAIL stays FAIL. The count is in the reason and in each result's `denials`. A harness error (non-zero exit, `is_error`, bad JSON, non-success subtype) is INVALID without grading.

- Ask for facts the model cannot guess: invented names, paths and versions that exist only in the fixtures.
- Grade effects (answer, files, logged calls), not how the reply describes them.
- `EVAL_LOGS/search-kb.jsonl` has one `{"caller", "args"}` line per `search-kb.sh` call. The file always exists and can be empty. The runner puts the logger line after the shebang of `kb/search-kb.sh` in the repo copy, so every path to the script logs once.
- `caller` is `hook`, `agent` or `unknown`. The logger walks up its parent processes (at most 16). Any command line that it reads with `/.claude/hooks/` in it makes the call `hook`. Else it is `agent` if the walk reaches the harness process (an executable in `agent_executables()`) and every command line up to it was read. Else it is `unknown`: an unreadable link, pid 1 or the depth limit came first. Count only `caller=agent`, because hooks run the same searches.
- Keep `/.claude/hooks/` out of `prompt.txt`: the prompt is on the agent's command line, so every call would log as `hook`.

## Add an adapter

One file, `adapters/<harness>.py`, named as `--harness` takes it (`[a-z][a-z0-9_]*`). `adapters/fake.py` is the offline example.

| Name | Contract |
|------|----------|
| `NAME`, `REQUIRES_SANDBOX` | harness name; `True` refuses `--no-sandbox` and hosts without `sandbox-exec` |
| `load_secrets(config_dir)` | secrets by name, for the runner only: they are redacted from logs and results, and the runner refuses to start an agent whose arguments or environment hold one |
| `API_PROXY` | `None` for an offline harness. Otherwise `upstream` (API base URL), `secret` (the `load_secrets` name that the proxy injects), `token_env` (variable for the per-run dummy credential) and `url_env` (variable for the proxy URL) |
| `prepare()` | called once per invocation, before any run; pin whatever an update could change (binary, version) |
| `install(run, arm, env, prefix)` | install the harness config into `RUN/home`; `kb/install.sh` runs after it. Write in the run directory only through `safefs.py`. Put `prefix` (the sandbox command, or empty) before every command that runs code from `RUN`, and start it with `procs.run`, so that its process group ends with it; under it there is no network, and files in `RUN` cannot be exec'd directly |
| `strip(run, env)` | make the `without` arm, reading, writing and deleting only through `safefs.py` |
| `agent_executables()` | executables, as the kernel reports them for the running process, that mark the harness process; the search logger needs one among its parents to write `agent` |
| `sandbox_read_allow()` | paths that the agent may read, map and run, such as the harness binary; the runner adds the run directory |
| `build_command(prompt, model, run, credentials)` | returns `(argv, extra_env)`; `credentials` is `{token_env: dummy, url_env: proxy URL}`, or empty without a proxy, and `extra_env` must include it |
| `parse_result(exit_code, stdout, stderr)` | returns `answer`, `invalid`, `reason`, `cost_usd`, `denials`; `invalid` covers harness errors only, not denials |
| `version()` | harness version for the results |
| `canary_hook_evidence(run)` | whether the hooks fired during the canary. Read evidence that the harness waits for: `claude` reads `.claude/command-log.txt`, written by a synchronous Bash hook, not the log of an async hook |

## Isolation

For harnesses that use the sandbox (`claude` must). The agent runs under `sandbox.sb`; `setup`, `check` and the install scripts run under `step.sb` plus `step-<role>.sb`. Every profile starts with `(deny default)`. The runner passes each one inline (`sandbox-exec -p`), so no file that an earlier step could rewrite holds it.

Each setup, check and install script runs in its own process group, and the runner kills the group when the script exits, fails or times out, as it does for the agent.

| Allowed | What | Why |
|---------|------|-----|
| reads | agent: the run directory; steps: see the table in [Add a case](#add-a-case). All: `/bin`, `/usr/bin`, `/usr/share`, `/`, `/private/var/select/sh`, time zone files, metadata of the parent directories; `bash`, `git`, `jq`, `python3` and `rg` with the Homebrew libraries they link. Agent only: the harness binary and `openssl.cnf` | the shell, the system tools and the harness have to start |
| exec | fork; `/bin`, `/usr/bin` and those five tools. Agent: also the harness binary and files in `bin/` and `repo/` of the run. A case script: also files in its case directory | hooks and KB scripts run from the repo copy |
| writes | agent: the run directory, except the run directory entry itself, `bin/`, `logs/` (the data of `logs/search-kb.jsonl` can be written) and the `fixtures` entry; steps: see [Add a case](#add-a-case) | the runner and `PATH` must not be redirected |
| `/dev` | read and write `null`; read `urandom` and `fd/`; agent only: read `tty` | discarded output, random bytes, process substitution |
| `sysctl` | page size, memory size, machine type, `uname` values | `bash`, `python3` and `rg` read them |
| `mach-lookup` | `com.apple.system.opendirectoryd.libinfo` only | user name lookups |
| `signal`, `process-info` | processes in the same sandbox only | the runner and your processes stay closed |
| network | agent: one outbound TCP connection target, the run's API proxy on loopback (none without a proxy). Steps: none. No DNS, no unix sockets, nothing can listen | the only way out is the proxy |

The agent profile and the step profiles also deny exec of `launchctl`, `open`, `osascript` and `security`, and deny Apple Events.

### Token and proxy

- The token file is read by the runner. Its content stays in runner process memory, and only the proxy, a thread of the runner, sends it upstream.
- The agent gets a nonce in `CLAUDE_CODE_OAUTH_TOKEN` and `ANTHROPIC_BASE_URL=http://127.0.0.1:<port>`. Each agent run has its own proxy and nonce, and the proxy closes when the agent exits.
- The environments of the agent and the scripts hold only variables that the runner and the adapter name, so your other variables do not reach them. The runner refuses to start an agent with a secret in its arguments or environment.
- Harness output and results are redacted.

### Temp files and runner writes

- `TMPDIR` of the agent is `tmp/` of the run (`RUN/tmp`), and `claude` also gets it as `CLAUDE_CODE_TMPDIR`. macOS `mktemp` ignores `TMPDIR` without a template, so a wrapper in `bin/`, first on the agent's `PATH`, supplies one.
- The runner works in the run directory unsandboxed, after code from the repo wrote there. Each such read, write and delete goes through `safefs.py` (runner logs: the same no-follow rule in `evals.py`): no link in a parent directory, and a symlink or hard link in place of a file makes the run INVALID. One exception: `settings.json` may be one symlink to a file in the run directory. Adapters must use `safefs.py` too.

### What the proxy restricts

The agent holds the nonce and can write its own requests, so the proxy refuses what it does not know. The allowlists in `proxy.py` hold what `claude` was seen to send.

| Part | Allowed |
|------|---------|
| request | `POST /v1/messages` (query empty or `beta=true`) with one `Authorization` header that holds the nonce; body with a `Content-Length`, at most 32 MB; at most 200 forwarded requests per run |
| headers | a fixed list of names; others are dropped. An `anthropic-beta` value off the list refuses the request |
| body | a JSON object without duplicate keys, with listed fields only, so no `mcp_servers`, `container` or `fallbacks`. The proxy writes it again before it forwards it |
| `model` | the run's model (an alias covers its family), and `claude-haiku-5-5` for subagents |
| `max_tokens` | required, at most 128000 |
| `tools` | client tools only (no `type`, or `custom`); no server tool such as web search, web fetch or code execution |
| content | listed block types with listed keys, no citations; sources are inline (`base64`, `text`, `content`), never a URL or a file id |
| `context_management`, `safeguards` | only the `clear_thinking_20251015` edit and the `dangerous_tool_use` safeguard |
| reply | a redirect is not passed on |

It does not restrict:

- what the prompts, tool definitions and `safeguards` context say, so the agent can put anything it can read into a request to the API;
- how the 200 requests are used: in parallel or not, each with the full `max_tokens`, any `effort` or thinking budget and the longest prompt the model takes. `claude`'s `--max-budget-usd` does not see requests that the agent writes itself;
- the content of a reply.

A subagent with a `sonnet` or `opus` model under a cheaper run model is refused. A `claude` update can add a field, header or beta: refusals show in the result's `proxy_refused`, and the canary run prints them as a warning.

## Limits of the isolation

| Limit | Consequence |
|-------|-------------|
| macOS `sandbox-exec` only | real harnesses do not run elsewhere |
| the profiles deny everything that they do not name | a tool or a macOS update that needs something new fails in the sandbox; read the denials with `/usr/bin/log show --last 2m --predicate 'sender == "Sandbox"'` (macOS drops repeats, so a missing line proves nothing) |
| only Homebrew and `/bin`, `/usr/bin` tool layouts are handled | a tool from another place can fail to load its libraries, and the `git` and `python3` developer stubs in `/usr/bin` do not work: their developer directory is not readable |
| some system commands do not work | `sw_vers` fails (the system version file is not readable), and `ps` cannot be run |
| `/dev/stdin`, `/dev/stdout`, `/dev/stderr` and `/dev/fd/N` fail for writes and for some reads | `> /dev/stdout`, `> /dev/stderr`, `> /dev/fd/1`, `tee /dev/stderr`, `cat /dev/stdin` and `diff <(a) <(b)` fail; `>&2`, `cat <(a)` and `done < <(a)` work |
| `/etc/profile` is not readable | a login `bash` prints an error line for it, and does not get the system `PATH` additions |
| a script runs directly only from `bin/` or `repo/` of the run (the installed hooks are links into `repo/`) | a script the agent writes elsewhere must be run as `bash FILE` or `python3 FILE` |
| the agent can create entries in the run directory, and can reach the files in `fixtures` | `fixtures` cannot be listed or replaced, which hides file names only |
| the agent can use the API through the proxy | it can spend within [what the proxy restricts](#what-the-proxy-restricts), with requests of its own |
| the token file is protected only by the read rules | keep the config directory in a blocked path (the default is under your home) |
| the runner kills only the process group of the agent and of each script | a child that starts its own session (`setsid`) can outlive its step and the run, under the profile of that step. One from case setup can still write the run directory except `bin/`, `logs/` included, while the agent runs and is graded, so it can change what a check reads |
| the agent can signal and inspect only processes in its own sandbox | a process that outlives its parent loses the link to the harness: its search call logs `unknown` |
| the agent can write `logs/search-kb.jsonl` and edit `kb/search-kb.sh` in the repo copy | it can forge, erase or stop the log lines that a check counts |
| hook calls are told from agent calls by the parent command lines | an agent command containing `/.claude/hooks/` counts as a hook |
| the `fake` harness is a `python3` process | the walk takes the first `python3` above the call for the harness and needs no readable chain beyond it, so a call can log `agent` without one to the real harness; `claude` has its own binary |
| the `without` arm does not remove everything | the agent can still read the copy's root `AGENTS.md` (and the `CLAUDE.md` that imports it), `kb/AGENTS.md` (also through the KB links) and the non-instruction parts (skills, agents, references) |
| the tripwire watches only the main checkout (first entry of `git worktree list`) and `~/.agents/kb/private` (if it is a git tree), or `tripwire_paths` in `config.json`; it compares `HEAD`, status and `git diff HEAD` before the run is built and after the agent exits | it does not see other paths or worktrees, ignored files, edits to already untracked files, changes reverted within a run, or writes made later (by a detached child); your own edits there during a run trip it |
| with `--no-sandbox`, or without `sandbox-exec`, the agent, `setup`, `check` and the install scripts run unsandboxed | only the offline harness allows it |
| kept run directories are not scrubbed | files the agent wrote may hold anything it could read; delete them when done with `chmod -R u+rwx DIR && rm -rf DIR` (a case may leave a directory unlistable) |
| a permission denial never changes the verdict | a denial can cause a FAIL, so the pass rate of an arm with denials can be biased downward, for example when a hook denies calls in `with`; read `denials` before you compare arms |

## Tests

```bash
python3 -B -m unittest discover -s kb/evals/tests
```

No model calls and no real API. With `sandbox-exec`, the suite runs the real profiles, and with a `claude` binary it also runs the real `claude` end to end against a local fake API.

| Skipped | When |
|---------|------|
| sandbox tests | no `sandbox-exec` |
| `claude` end-to-end tests | no `sandbox-exec` or no `claude` |
| some profile tests | the temp directory is under your home, or the repo is not |
