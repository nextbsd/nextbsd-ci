# login.exp.inc — get a usable shell on the booted system.
#
# Banner: captured for the BOOT-BANNER manifest marker. getty's banner and
# hostnamed's synthesis race (launchd dispatches them in parallel): the
# first-boot banner consistently loses and shows 'Amnesiac', while kern.hostname
# is set correctly (HOSTNAMED-OK proves it downstream) and the second getty
# respawn shows the synthesized name. The verdict policy comes from the
# manifest (NB_BANNER_POLICY); a mismatch is RECORDED here and decided in
# suite-tail so the suite still runs in the meantime.
#
# Login: root is disabled the way Darwin does it (nextbsd-overlays f9dcd5b —
# the password field went from empty to "*"), so admin is the way in on the
# Apple image; the userland-native CI image still carries a live root, so a
# "Login incorrect" on admin falls back to root. Where automatic login is
# configured there is no prompt at all, so both paths are handled rather than
# assuming either.
#
# Exit 2 (not 1) for the "never got there" timeouts below: a boot that never
# completes is categorically different from an assertion that fails, and
# boot_soft must not hide it (nextbsd-userland#87/#117: an 8-minute hang once
# reported pass). Every consumer workflow re-gates on rc==2 regardless of
# boot_soft.

set early_name ""
set banner_fail ""
expect {
    timeout {
        puts "\nFAIL: boot banner not seen within $timeout s (the global budget)"
        exit 2
    }
    -re $re_panic {
        puts "\nFAIL: kernel panic during boot"
        exit 1
    }
    -re $re_early_init {
        set early_name $expect_out(1,string)
        exp_continue
    }
    -re $re_boot_banner {
        set banner_name $expect_out(1,string)
        if {$banner_name eq "Amnesiac" || $banner_name eq "localhost" || ($early_name ne "" && $banner_name ne $early_name)} {
            set banner_fail "banner shows '$banner_name' (early-init synthesized '$early_name')"
            puts "\nWARN: BOOT-BANNER — $banner_fail (recorded; decided after the suite)"
        } else {
            puts "\nOK: BOOT-BANNER-OK — getty shows the synthesized hostname '$banner_name'"
        }
    }
}

# Get a usable shell, in two stages.
#
# Stage 1 waits for the nextbsd-fetch login banner ("Welcome to NextBSD!",
# run from /etc/zprofile at login, so it prints INSIDE the shell after the
# autologin -- proof the shell is alive), or a login prompt / the session
# message on an image that does not autologin. The CI images are
# headless-console (no desktop login window), so nextbsd-fetch always prints
# after a clean login; it is the hard "shell is alive" gate.
#
# Stage 2 (below) waits for the shell prompt (re_shell_prompt) -- proof the shell is
# idle and accepting input, which the banner alone does not establish (it
# renders before the shell settles). The % only counts once the banner (or
# login) has been seen, so a stray driver line ending in % before the banner
# can't false-trigger it.
#
# The window is capped (180s) so a hung image bails quickly instead of waiting
# out the whole NB_TIMEOUT_GLOBAL. The "login on console as ..." session message
# is a syslog line that only reaches the console when syslogd is unreachable
# (a lost race on arm64, nextbsd-userland#289), so it is a secondary signal,
# not the gate.
set _saved_login_timeout $timeout
if {$timeout > 180} { set timeout 180 }
set at_login 1
# Set when the login below already consumed the shell prompt, so stage 2 does
# not wait out the whole budget for a second one.
set at_prompt 0
expect {
    timeout {
        puts "\n... no login prompt and no session message; probing for a shell"
        # The sentinel is typed with quotes in the middle, so only the shell's
        # output can match it, never the terminal's echo of the typed line.
        send "\r"
        send "echo NB-SHELL'-'READY\r"
        expect {
            -timeout 90
            timeout {
                puts "\nFAIL: no 'login:' prompt, no session message, and no shell responded"
                exit 2
            }
            -re $re_panic {
                puts "\nFAIL: kernel panic during boot"
                exit 1
            }
            "NB-SHELL-READY" {
                set at_login 0
                puts "\nOK: automatic session confirmed by probe"
            }
        }
    }
    -re $re_panic {
        puts "\nFAIL: kernel panic during boot"
        exit 1
    }
    -re $re_fetch_banner {
        set at_login 0
        puts "\nOK: shell alive (nextbsd-fetch banner)"
    }
    "login:" { puts "\nOK: boot reached the login prompt" }
    -re $re_session_msg {
        set at_login 0
        puts "\nOK: boot logged in automatically as $expect_out(1,string)"
    }
}
set timeout $_saved_login_timeout

if {$at_login} {
    send "admin\r"
    expect {
        timeout {
            puts "\nFAIL: no response after sending admin"
            exit 1
        }
        "Login incorrect" {
            # The Apple image disabled root; the userland-native image allows it.
            send "root\r"
            expect {
                timeout {
                    puts "\nFAIL: no response after sending root"
                    exit 1
                }
                "Login incorrect" {
                    puts "\nFAIL: both admin and root logins rejected"
                    exit 1
                }
                "Password:" { send "\r"; exp_continue }
                -re $re_shell_prompt { set at_prompt 1; puts "\nOK: at root shell prompt" }
                -re $re_login_prompt { set at_prompt 1; puts "\nOK: at root shell prompt" }
            }
        }
        "Password:" { send "\r"; exp_continue }
        -re $re_shell_prompt { set at_prompt 1; puts "\nOK: logged in as admin" }
        -re $re_login_prompt { set at_prompt 1; puts "\nOK: logged in as admin" }
    }
}
# Stage 2: the shell prompt (the shell is idle/ready). Skipped when the login
# above already matched it: an image without automatic login (a Desktop image,
# whose graphical login turns console autologin off) prints exactly one prompt
# after `admin`, and waiting for another one stalled for the whole global
# budget (8 minutes) before the probe answered. The % only counts once
# the fetch banner (or the login above) has already been seen, so a stray
# driver line ending in % before the banner can't false-trigger it. On timeout
# (the prompt never rendered), probe for a shell before concluding anything.
if {!$at_prompt} {
expect {
    timeout {
        send "\r"
        send "echo NB-SHELL'-'READY\r"
        expect {
            -timeout 90
            timeout {
                puts "\nFAIL: no shell prompt, and no shell responded to the probe"
                exit 2
            }
            -re $re_panic {
                puts "\nFAIL: kernel panic during boot"
                exit 1
            }
            "NB-SHELL-READY" {
                puts "\nOK: shell confirmed by probe"
            }
        }
    }
    -re $re_panic {
        puts "\nFAIL: kernel panic during boot"
        exit 1
    }
    -re $re_shell_prompt {
        puts "\nOK: shell prompt (idle/ready)"
    }
}
}
# admin is not root (and on the Apple image root is disabled), so wrap the
# privileged commands rather than repeating the test at each one. A function,
# so it behaves the same in sh and in zsh, which is admin's shell.
send "r() { if \[ \"\$(id -u)\" = 0 \]; then \"\$@\"; else sudo \"\$@\"; fi; }\r"

# Mute the kernel console for the rest of the session (NB_CONSOLE_MUTE=0 opts
# out). The boot is verbose on purpose: the serial transcript up to here is
# the diagnostic. After the login, though, kernel text and the harness's
# command protocol share one serial line, and the kernel writes between any
# two characters: kextd is often still loading drivers when a login
# completes, and their attach lines (DRM, VT, iokit matching, the CTF notes of
# nextbsd/nextbsd-kernel-extensions-graphics#54) landed inside command output
# ("27.1.0-failed to load CTF for IntelEM", "NB-DESK-JOB Wind<drm line>owServer"),
# so sentinels and values stopped matching (nextbsd/nextbsd#1145). A wait for
# silence only narrows that race; a late "em0: Link is up" or "FIB: ..." still
# lands somewhere. kern.consmute stops kernel output on the console only: the
# shell's output goes through its tty and is unaffected, every message stays
# in the message buffer (dmesg), and a panic unmutes (vpanic clears cn_mute),
# so a panic still reaches re_panic. teardown.exp.inc unmutes before the
# poweroff, whose kernel lines it reads.
#
# The sentinel wait is not optional: r() runs sudo, and sudo gives the command
# a pty of its own, so anything typed while it runs goes to sysctl instead of
# the shell (a typed sync echo was lost that way). The sentinel prints after
# the mute is in effect, so no kernel text can split it.
if {![info exists env(NB_CONSOLE_MUTE)] || $env(NB_CONSOLE_MUTE) ne "0"} {
    set _saved_quiet_timeout $timeout
    set timeout 60
    send "r sysctl kern.consmute=1 >/dev/null 2>&1; echo NB-QUIET'-'DONE\r"
    expect {
        timeout { puts "\nWARN: the kernel console mute did not answer within 60s; going on unmuted" }
        -re $re_panic { puts "\nFAIL: kernel panic after the login"; exit 1 }
        "NB-QUIET-DONE" { puts "\nOK: kernel console muted for the session (kern.consmute=1)" }
    }
    set timeout $_saved_quiet_timeout
}
