# teardown.exp.inc — power off THROUGH launchd, and verify it happened.
#
# Ported from nextbsd-userland's tests/boot-test.sh, the most hardened of the
# five diverged copies. `shutdown -p now` signals PID 1 with SIGUSR2 per the
# BSD init(8) protocol, so this stage gates nextbsd#398 (the pre-fix launchd
# treated SIGUSR2 as a debug-log toggle and the system stalled forever after
# "System shutdown time has arrived").
#
# Discriminators, because -no-reboot makes qemu exit on EITHER outcome:
#   "Powering system off"  = RB_POWEROFF honored  -> SHUTDOWN-P-OK
#   "Rebooting"            = wrong reboot_flags   -> FAIL (exit 1)
#   timeout                = the #398 stall        -> FAIL, then halt -p
#                           (bypasses init, so the runner is never left
#                            hanging; still exit 1)
#
# nextbsd#503: the command's exit status is captured via the NB-SHUTDOWN-RC
# sentinel (appended with `; echo ... $?`). A shutdown that SUCCEEDS powers
# the VM off and the sentinel never prints, so the sentinel appears only on
# the "returned early without powering off" path -- the datum the ticket asked
# for (a silent non-zero was previously invisible). Seeing the banner but qemu
# not exiting within the budget is now a hard FAIL, not an informational WARN.
#
# Two things historically made this stage fail intermittently, and neither was
# a stall in launchd:
#   1. The poweroff was timed from when the command went out rather than from
#      the last sign of life, so a slow-but-working shutdown could trip the
#      budget (vnlru and syncer are each granted "max 60 seconds" to stop).
#      Progress markers reset the clock, which still catches a genuine stall
#      (no output at all).
#   2. The poweroff was sent without waiting for a shell prompt. The previous
#      block can leave the rest of its line and the prompt unconsumed, and
#      sending into that races the tty: zsh sees an empty line, prints a fresh
#      prompt, and `shutdown` never runs at all. So synchronise on a sentinel
#      first, then send.
#
# The wait is bounded on its own (60 s), not by whatever budget the previous
# block left: once the sentinel is back the prompt follows at once, and a
# prompt the pattern misses must not cost the whole global budget (8 minutes
# a lane, nextbsd/nextbsd#1145).
#
# login.exp.inc muted the kernel console for the session; this stage reads the
# shutdown's kernel lines, so the same command line unmutes first (and so does
# each forced halt below).

set timeout 60
send "\r"
send "echo NB-PRE'-'SHUTDOWN\r"
expect {
    timeout              { puts "\nWARN: no prompt before poweroff; sending anyway" }
    "NB-PRE-SHUTDOWN"    { exp_continue }
    -re $re_shell_prompt { }
}

send "r sysctl kern.consmute=0 >/dev/null 2>&1; r shutdown -p now; echo NB-SHUTDOWN-RC=\$?\r"
set timeout 180
set shutdown_progress 0
set shutdown_rc ""
expect {
    -re $re_shutdown_wait {
        set shutdown_progress 1
        exp_continue
    }
    -re {NB-SHUTDOWN-RC=([0-9]+)} {
        set shutdown_rc $expect_out(1,string)
        set shutdown_progress 1
        puts "\nNOTE: shutdown -p returned early (rc=$shutdown_rc) without powering off (the nextbsd#503 class); watching for a late poweroff"
        exp_continue
    }
    timeout {
        if {$shutdown_rc ne ""} {
            puts "\nFAIL: SHUTDOWN-P — shutdown -p returned early (rc=$shutdown_rc) and the system never powered off within 180s (nextbsd#503)"
        } elseif {$shutdown_progress} {
            puts "\nFAIL: SHUTDOWN-P — shutdown was progressing but produced nothing for 180s and never powered off"
        } else {
            puts "\nFAIL: SHUTDOWN-P — no response at all within 180s of shutdown -p (init-protocol stall; this is what nextbsd#398 was)"
        }
        send "\r"
        sleep 1
        send "r sysctl kern.consmute=0 >/dev/null 2>&1; r halt -p\r"
        expect { timeout {} eof {} "Uptime:" {} }
        catch { close }
        catch { wait }
        exit 1
    }
    -re $re_reboot {
        puts "\nFAIL: SHUTDOWN-P — system REBOOTED on shutdown -p (reboot_flags not honored, nextbsd#398)"
        catch { close }
        catch { wait }
        exit 1
    }
    -re $re_poweroff {
        puts "\nOK: SHUTDOWN-P-OK — launchd honored the init poweroff protocol (shutdown -p -> SIGUSR2 -> RB_HALT|RB_POWEROFF)"
        # The banner means the shutdown sequence STARTED; the gate is the VM
        # actually going away. A banner with no qemu exit within the budget is
        # the nextbsd#503 class (shutdown returned, system wedged) and is now
        # a hard FAIL -- previously an informational WARN that shipped a stuck
        # VM green.
        expect {
            timeout {
                puts "\nFAIL: SHUTDOWN-P — poweroff banner seen but qemu did not exit within 180s (nextbsd#503); forcing halt -p"
                send "\r"
                sleep 1
                send "r sysctl kern.consmute=0 >/dev/null 2>&1; r halt -p\r"
                expect { timeout {} eof {} "Uptime:" {} }
                catch { close }
                catch { wait }
                exit 1
            }
            eof { puts "\nOK: VM exited after poweroff" }
        }
    }
    eof {
        # Poweroff paths without a console banner (e.g. arm64 PSCI) go straight
        # to qemu exit. "Rebooting..." is always printed on the reboot path
        # (kern_shutdown.c), so a silent exit here is a poweroff.
        puts "\nOK: SHUTDOWN-P-OK — VM exited on shutdown -p (bannerless poweroff path)"
    }
}

# A clean poweroff hits eof, which auto-closes the spawn — an explicit `close`
# then throws "spawn id ... not open" and (uncaught) fails an otherwise-passing
# boot. Guard both so teardown never turns a green boot red. (nextbsd#369)
catch { close }
catch { wait }
