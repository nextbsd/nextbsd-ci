# patterns.tcl — the serial-stream regexes, in one place.
#
# Sourced first by every harness .exp.inc file, and independently by
# selftest/regex-golden.exp, so the golden test asserts on exactly the
# patterns the harness matches. If a pattern must change, it changes here,
# once, and the golden test re-proves it against production stream samples.
#
# Provenance: the loader/banner/login/teardown patterns are the strings the
# five diverged copies carried (nextbsd/tests/loader.exp.inc,
# nextbsd-userland/tests/boot-test.sh). Every pattern is brace-quoted with
# explicit character classes, so it compiles the same under any Tcl
# double-quote backslash behavior: the production runners match the
# double-quoted forms, and the selftest (same runners) re-proves the
# brace forms against the same stream shapes.
#
# re_summary is new (the T1 sentinel contract).

# The loader's autoboot countdown line (EDK2) and its UEFI self-identification.
# Brand-agnostic: the kernel rebranded ostype to NextBSD; the UEFI loader may
# still say FreeBSD. Matched, neither a rebrand nor a rename breaks the handshake.
set re_hit_enter  {Hit \[Enter\]}
set re_efi_banner {[A-Za-z]*BSD/[A-Za-z0-9._-]+ EFI}

# The loader's console report, printed right after it reads /efi/freebsd/
# loader.env ("   Console: efi (0x20000000)"). `comconsole` here is the proof
# the harness-written loader.env was applied (harness/loader-env.sh), so the
# loader can autoboot with no keystrokes; `efi` means it was not.
set re_loader_console {Console: ([a-z]+)[ ,(]}

# getty's boot banner: "<ostype>/<machine> (HOSTNAME) (console)". The
# hostname is captured for the BOOT-BANNER marker (the early-init race,
# nextbsd#325).
set re_boot_banner {[A-Za-z]*BSD/[A-Za-z0-9_]+ \(([A-Za-z0-9._-]+)\) \(console\)}
set re_early_init  {early-init: sethostname\('([^']+)'\)}

# login(1)'s session message (a syslog line that only reaches the console when
# syslogd is unreachable — nextbsd-userland#289) and the shell prompt.
set re_session_msg  {login on console as ([a-z_][a-z0-9_.-]*)}
# The prompt, at the end of what has arrived. zsh's line editor writes
# terminal-mode sequences straight after drawing the prompt: ESC[?2004h
# (bracketed paste on) on every NextBSD image. When the prompt and that
# sequence come in one read, a bare `[#%$] $` never matches, and each wait
# ran out its whole budget (8 minutes) before a fallback carried the boot
# (nextbsd/nextbsd#1145: img-test Server arm64, 18 minutes against 2). With
# one CPU they used to arrive in two reads; with -smp 2 they mostly don't.
# So any CSI sequences after the prompt's trailing space are allowed.
set re_shell_prompt {[#%$] (?:\x1b\[[0-9;?]*[A-Za-z])*$}
# The prompt as a login draws it (user@host cwd %), anywhere in the buffer.
# For the login only: nothing has been typed yet, so it cannot match a
# command's echo, and kernel text written straight after the prompt (kextd
# still loading drivers when a Desktop image's login completes) does not hide
# it the way it hides the end-anchored re_shell_prompt.
set re_login_prompt {@[^\r\n]* [#%$] }

# nextbsd-fetch(1) login banner (nextbsd-userland#298): "Welcome to NextBSD!".
# Run from /etc/zprofile at login, so it prints INSIDE the shell after the
# autologin -- proof the shell is alive. On the console it is ANSI-coloured
# (ESC[1;97m ... ESC[0m), so match the bare text; the wrappers are inert.
# Gated off where a desktop login window answers first, but the CI images are
# headless-console, so this always prints after a clean login.
set re_fetch_banner {Welcome to NextBSD!}

# The panic family, and the loader's "we are leaving the prompt" signals.
# `panic:` carries the colon: a real kernel panic prints "panic: <reason>",
# but on-image suites print the bare word in a PASS result ("...no panic
# under 2s") and a bare `panic` would false-fire on it. `Fatal trap` /
# `Fatal data abort` are already specific enough to leave alone.
set re_panic   {panic:|Fatal trap|Fatal data abort}
set re_boot_go {Booting|/boot/kernel/kernel|Loading kernel|---<<}
# A `boot` the loader could not carry out. Seen when the UART dropped the `-`
# of `boot -v`: the loader took `v` as a kernel name, printed `Loading
# kernel...` (which re_boot_go matches) and then gave up back at the prompt
# (nextbsd-kernel job 128521056625).
set re_boot_fail {Failed to load kernel|can't load 'kernel'}

# Teardown: shutdown(8) progress markers, the poweroff line, the reboot line.
set re_shutdown_wait {Waiting \(max [0-9]+ seconds\)|Syncing disks|All buffers synced|Uptime:}
set re_poweroff      {Powering system off}
set re_reboot        {Rebooting|rebooting}

# The sentinel (T1): one aggregate line per on-image suite.
set re_summary {NEXTBSD-TEST-SUMMARY ok=([0-9]+) fail=([0-9]+) skip=([0-9]+)}

# A capability marker line (T1): "<NAME>-<OK|SKIP|FAIL>".
# Matched by ONE arm PER SUFFIX plus a runtime policy table (nb_pol/nb_reason):
# the runners' expect takes the first arm in file order that matches ANYWHERE
# in the buffer, so 93 sorted per-marker arms let a marker whose text arrives
# late in the stream match first and consume every marker in between. And this
# expect does not populate expect_out(string) / expect_out(2,string) for the
# single-alternation marker pattern, so the marker name must be group 1 and the
# suffix is fixed per arm. The line-end tail stays out of the pattern: a
# (\\r\\n|\\n) tail group makes the arm never match in this expect, even
# though the same pattern matches under plain regexp (the golden proves it).
set re_marker_ok   {([A-Z0-9][A-Z0-9-]*)-OK}
set re_marker_fail {([A-Z0-9][A-Z0-9-]*)-FAIL}
set re_marker_skip {([A-Z0-9][A-Z0-9-]*)-SKIP}
# The rest of a marker's line, read after a gating -FAIL arm so the suite's
# reason reaches the transcript (nextbsd-userland#631). Anchored at the start
# of the unread buffer, which is where the -FAIL arm's match ended.
set re_marker_rest {^([^\r\n]*)[\r\n]}
