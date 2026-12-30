-- Proofs for scripts/repository-login.sh and the step in action.yml that runs it.
--
-- Each proof runs the script with HOME set to a scratch directory, so the ~/.netrc it writes is
-- one the proof made and reads back, and with fake `uv` and `python` first on PATH. The fakes
-- record every call (their arguments and environment) so a proof can show no credential reached
-- them. PATH is otherwise only the system directories, so the script sees no real toolchain.
--
-- LOGIN_SCRIPT points the suite at another copy of the script (to see a proof go red against a
-- broken version).

local SCRIPT = os.getenv("LOGIN_SCRIPT") or (prova.root .. "/scripts/repository-login.sh")
local D = "docs/design/login.md#"

-- The fakes. Each call appends its name, its arguments and its environment to $FAKE_LOG.
local FAKE = [=[#!/usr/bin/env bash
{ printf '%s' "$(basename "$0")"; printf ' %s' "$@"; printf '\n'; env; } >> "$FAKE_LOG"
exit 0
]=]

local function lines(s)
  local out = {}
  for l in (s or ""):gmatch("[^\n]+") do out[#out + 1] = l end
  return out
end

-- A scratch HOME with the fakes on PATH.
local function world(t, name)
  local root = t:tempdir(name or "world")
  local w = { root = root, home = root .. "/home", bin = root .. "/bin", log = root .. "/fakes.log" }
  w.netrc = w.home .. "/.netrc"
  fs.mkdir(w.home)
  fs.mkdir(w.bin)
  for _, name in ipairs({ "uv", "python", "python3" }) do
    fs.write(w.bin .. "/" .. name, FAKE)
    shell.run({ "chmod", "+x", w.bin .. "/" .. name }, { check = true })
  end
  fs.write(w.log, "")

  -- Run the script with `credentials` as given (nil: unset).
  function w.login(credentials)
    local e = { PATH = w.bin .. ":/usr/bin:/bin", HOME = w.home, FAKE_LOG = w.log }
    if credentials ~= nil then e.INPUT_CREDENTIALS = credentials end
    local r = shell.run({ "bash", SCRIPT }, { cwd = w.home, env = e, timeout = "30s" })
    return { code = r.code, stdout = r.stdout or "", stderr = r.stderr or "", log = (r.stdout or "") .. (r.stderr or "") }
  end

  function w.entries()
    if not fs.exists(w.netrc) then return {} end
    return lines(fs.read(w.netrc))
  end

  return w
end

local function opts(covers)
  return { requires = { "bash" }, covers = covers }
end

-- ── the step ─────────────────────────────────────────────────────────────────────────────────

prova.test("action.yml runs the script with the credentials in the environment", opts({ D .. "step-wired" }), function(t)
  local action = fs.read(prova.root .. "/action.yml")
  t:expect(action):contains("INPUT_CREDENTIALS: ${{ inputs.credentials }}")
  t:expect(action):contains('run: bash "${GITHUB_ACTION_PATH}/scripts/repository-login.sh"')
  local runs = 0
  for run in action:gmatch("run: ([^\n]+)") do
    runs = runs + 1
    t:expect(run, "a run line interpolates an expression"):never():contains("${{")
  end
  t:expect(runs, "one bash step"):equals(1)
  t:expect(action, "no multi-line run block"):never():contains("run: |")
end)

-- ── credentials are never echoed ─────────────────────────────────────────────────────────────

-- Secrets that would be easy to leak: one each for an accepted mapping, a mapping with no
-- password, and a mapping with no username, plus one shaped like shell code.
local USER = "prova-user-7f3a9"
local PASS = "s3cr3t-pa55:with=odd$(chars)"
local LONE_USER = "lonely-user-c41d2"
local LONE_PASS = "lonely-pass-9e8b7"

prova.test("no username or password reaches stdout, stderr or uv/python", opts({ D .. "credentials-never-echoed" }), function(t)
  local w = world(t)
  local creds = table.concat({
    "pypi=" .. USER .. ":" .. PASS,
    "registry.example.com=" .. USER .. ":" .. PASS,
    "nopass.example.com=" .. LONE_USER .. ":",
    "nouser.example.com=:" .. LONE_PASS,
    LONE_USER .. ":" .. LONE_PASS,
  }, "\n")
  local r = w.login(creds)
  t:expect(r.code, r.log):equals(0)
  -- The run did something: the accepted mappings are in ~/.netrc, the rejected one was reported.
  t:expect(#w.entries(), fs.read(w.netrc)):equals(2)
  t:expect(r.stdout):contains("Warning: Invalid credentials format for nopass.example.com")
  t:expect(r.stdout):contains("Warning: Invalid credentials format for nouser.example.com")
  for _, secret in ipairs({ USER, PASS, LONE_USER, LONE_PASS }) do
    t:expect(r.stdout, "stdout holds a credential"):never():contains(secret)
    t:expect(r.stderr, "stderr holds a credential"):never():contains(secret)
    t:expect(fs.read(w.log), "a fake was handed a credential"):never():contains(secret)
  end
end)

prova.test("the failure paths print no credential either", opts({ D .. "credentials-never-echoed" }), function(t)
  local w = world(t)
  -- ~/.netrc is a directory: the append fails, and the step reports which registry failed.
  fs.mkdir(w.netrc)
  local r = w.login("pypi=" .. USER .. ":" .. PASS)
  t:expect(r.code, "the step fails"):never():equals(0)
  for _, secret in ipairs({ USER, PASS }) do
    t:expect(r.log, "output holds a credential"):never():contains(secret)
    t:expect(fs.read(w.log)):never():contains(secret)
  end
end)

prova.test("no credential is handed to another program as an argument", opts({ D .. "credentials-never-echoed" }), function(t)
  local w = world(t)
  -- Run the script under bash -x with its stderr (the trace) sent to a file: each traced simple
  -- command names what it ran, with its arguments expanded. Only builtins may see the
  -- credentials; an external command (cp, touch, chmod, ...) traced with one fails this.
  local trace = w.root .. "/trace"
  local e = { PATH = w.bin .. ":/usr/bin:/bin", HOME = w.home, FAKE_LOG = w.log,
    INPUT_CREDENTIALS = "pypi=" .. USER .. ":" .. PASS }
  local r = shell.run({ "bash", "-c", 'bash -x "$2" 2>"$1"', "_", trace, SCRIPT },
    { cwd = w.home, env = e, timeout = "30s" })
  t:expect(r.code, (r.stdout or "") .. (r.stderr or "")):equals(0)
  local externals = {}
  for _, l in ipairs(lines(fs.read(trace))) do
    local cmd = l:match("^%++ (%S+)")
    if cmd then
      local first = cmd
      local p = shell.run({ "bash", "-c", 'type -t -- "$1"', "_", first }, { env = { PATH = e.PATH } })
      if (p.stdout or ""):match("file") then
        externals[#externals + 1] = l
        t:expect(l, "an external command was given a credential"):never():contains(PASS)
        t:expect(l, "an external command was given a credential"):never():contains(USER)
      end
    end
  end
  -- The script does run external commands; the check above saw them.
  t:expect(#externals, "no external command traced in:\n" .. fs.read(trace)):gt(0)
end)

prova.test("~/.netrc is mode 600 before a credential is written", opts({ D .. "netrc-private" }), function(t)
  local w = world(t)
  fs.write(w.netrc, "")
  shell.run({ "chmod", "644", w.netrc }, { check = true })
  local r = w.login("pypi=" .. USER .. ":" .. PASS)
  t:expect(r.code, r.log):equals(0)
  local mode = shell.run({ "bash", "-c", 'ls -l "$1" | cut -c1-10', "_", w.netrc }, { check = true }).stdout
  t:expect((mode:gsub("%s+$", ""))):equals("-rw-------")
  -- An empty credentials input still leaves the file private: mode is set before validation.
  local w2 = world(t, "second")
  w2.login("")
  local mode2 = shell.run({ "bash", "-c", 'ls -l "$1" | cut -c1-10', "_", w2.netrc }, { check = true }).stdout
  t:expect((mode2:gsub("%s+$", ""))):equals("-rw-------")
end)

-- ── the entries ──────────────────────────────────────────────────────────────────────────────

prova.test("each mapping appends one machine line, in order", opts({ D .. "netrc-entries" }), function(t)
  local w = world(t)
  local r = w.login("a.example.com=alice:pw1\nb.example.com=bob:pa:ss=word")
  t:expect(r.code, r.log):equals(0)
  local e = w.entries()
  t:expect(#e):equals(2)
  t:expect(e[1]):equals("machine a.example.com login alice password pw1")
  t:expect(e[2]):equals("machine b.example.com login bob password pa:ss=word")
  t:expect(r.stdout):contains("✓ Credentials configured for a.example.com (a.example.com)")
  t:expect(r.stdout):contains("Authentication setup completed successfully")
end)

prova.test("a credential shaped like shell code is written as data", opts({ D .. "netrc-entries" }), function(t)
  local w = world(t)
  local marker = w.root .. "/pwned"
  local pass = "x' ; touch " .. marker .. " ; '$(touch " .. marker .. ")`touch " .. marker .. "`"
  local r = w.login("h.example.com=u:" .. pass)
  t:expect(r.code, r.log):equals(0)
  t:expect(fs.exists(marker), "the credential ran as shell code"):is_false()
  t:expect(w.entries()[1]):equals("machine h.example.com login u password " .. pass)
end)

prova.test("pypi and testpypi map to their upload hosts; others are the host", opts({ D .. "hostname-mapping" }), function(t)
  local w = world(t)
  local r = w.login("pypi=u1:p1\ntestpypi=u2:p2\nnexus.example.com/repository/pypi=u3:p3")
  t:expect(r.code, r.log):equals(0)
  local e = w.entries()
  t:expect(e[1]):equals("machine upload.pypi.org login u1 password p1")
  t:expect(e[2]):equals("machine test.pypi.org login u2 password p2")
  t:expect(e[3]):equals("machine nexus.example.com/repository/pypi login u3 password p3")
  t:expect(r.stdout):contains("✓ Credentials configured for pypi (upload.pypi.org)")
  t:expect(r.stdout):contains("✓ Credentials configured for testpypi (test.pypi.org)")
end)

prova.test("malformed lines are skipped; the rest are written", opts({ D .. "malformed-skipped" }), function(t)
  local w = world(t)
  local r = w.login("\nnoequals\n=u:p\nempty.example.com=\nnopass.example.com=u:\nnouser.example.com=:p\ngood.example.com=u:p\n")
  t:expect(r.code, r.log):equals(0)
  local e = w.entries()
  t:expect(#e, fs.read(w.netrc)):equals(1)
  t:expect(e[1]):equals("machine good.example.com login u password p")
  local warnings = 0
  for _, l in ipairs(lines(r.stdout)) do
    if l:match("^Warning:") then warnings = warnings + 1 end
  end
  t:expect(warnings, r.stdout):equals(2)
  t:expect(r.stdout):contains("Warning: Invalid credentials format for nopass.example.com (expected format: registry=user:password)")
  t:expect(r.stdout):contains("Warning: Invalid credentials format for nouser.example.com")
end)

prova.test("empty credentials fail the step and write nothing", opts({ D .. "no-credentials-fails" }), function(t)
  local w = world(t)
  local r = w.login("")
  t:expect(r.code):equals(1)
  t:expect(r.stdout):contains("Error: No credentials provided")
  t:expect(#w.entries()):equals(0)
  local w2 = world(t, "second")
  t:expect(w2.login(nil).code, "unset is empty"):equals(1)
end)

-- ── an existing ~/.netrc ─────────────────────────────────────────────────────────────────────

prova.test("an existing ~/.netrc is backed up and appended to", opts({ D .. "existing-netrc-kept" }), function(t)
  local w = world(t)
  local before = "machine old.example.com login o password q\n"
  fs.write(w.netrc, before)
  local r = w.login("new.example.com=n:m")
  t:expect(r.code, r.log):equals(0)
  t:expect(r.stdout):contains("Existing .netrc backed up to ~/.netrc.backup")
  t:expect(fs.read(w.home .. "/.netrc.backup")):equals(before)
  local e = w.entries()
  t:expect(e[1]):equals("machine old.example.com login o password q")
  t:expect(e[2]):equals("machine new.example.com login n password m")
  -- No backup is made, or mentioned, when there was nothing to back up.
  local w2 = world(t, "second")
  local r2 = w2.login("new.example.com=n:m")
  t:expect(r2.stdout):never():contains("backed up")
  t:expect(fs.exists(w2.home .. "/.netrc.backup")):is_false()
end)
