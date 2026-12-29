# mock-guest.tcl — a test double that stands in for qemu.
#
# Spawned through the NB_QEMU_ARGV hook in harness/spawn.exp.inc. It prints a
# production-shaped serial stream (loader -> kernel -> getty banner -> login
# -> zsh -> suite markers -> sentinel -> end-state -> poweroff) and answers
# the harness's input at each phase, so the REAL harness code runs end to end:
# the same expect scripts, the same generated arms, the same exit classes.
#
# env:
#   NB_SELFTEST        ok (default) | fail | nosummary | deadend | reboot
#   NB_SELFTEST_MARKERS  path to the plan from `gen-arms.tcl list`:
#                         one `OK|SKIP|FAIL <marker> <owner>` line each;
#                         kernel-extensions markers go to the iokit suite,
#                         the rest to the launchd-mach suite
#   NB_ARCH            arch name to print in the getty banner
#   NB_SELFTEST_LOADER efi (default) | env | dropdash — the loader's shape:
#                         efi       no loader.env: console efi, the harness
#                                   types the contract at the OK prompt
#                         env       loader.env applied: console comconsole,
#                                   autoboot with NOTHING typed (any loader
#                                   command reaching the guest is a failure)
#                         dropdash  efi, and the first `boot -v` arrives as
#                                   `boot v` (the UART drop, nextbsd-kernel
#                                   job 128521056625): the harness must resend
#   NB_SELFTEST_NOISE  1 = the kernel keeps writing after the login, as kextd
#                         does on a Desktop image (nextbsd/nextbsd#1145): a
#                         kernel line follows the login prompt in the same
#                         write, and until the harness mutes the console
#                         (kern.consmute=1) every line of command output has
#                         a kernel line spliced into its middle
#
# The prompt is zsh's: "admin@selftest ~ % " and then ESC[?2004h (bracketed
# paste on) in the same write, the shape that hid every prompt from a bare
# `[#%$] $` (nextbsd/nextbsd#1145).
#
# Mode semantics (the exit class the harness is expected to reach):
#   ok         every marker OK/SKIP per the plan, sentinel fail=0  -> rc 0
#   fail       the plan's FAIL marker emits -FAIL                   -> rc 1
#   nosummary  markers emitted, sentinel line never printed         -> rc 2
#   deadend    process exits after the first marker                 -> rc 2
#   reboot     answers shutdown -p with a reboot                    -> rc 1

set mode ok
if {[info exists env(NB_SELFTEST)] && $env(NB_SELFTEST) ne ""} { set mode $env(NB_SELFTEST) }
set arch amd64
if {[info exists env(NB_ARCH)] && $env(NB_ARCH) ne ""} { set arch $env(NB_ARCH) }

# flush every time: tclsh line-buffers a tty stdout, so an un-newlined prompt
# (the loader's "OK ") would sit in the buffer forever and the handshake would
# stall. Real qemu writes unbuffered; the mock must behave the same.
proc say {line} { puts -nonewline "$line\r\n"; flush stdout }
proc sayraw {s} { puts -nonewline $s; flush stdout }
proc prompt {} { sayraw "admin@selftest ~ % \033\[?2004h" }

# The kernel console (NB_SELFTEST_NOISE): one kext's CTF note, the line the
# production boots printed into the middle of command output.
set noise 0
if {[info exists env(NB_SELFTEST_NOISE)] && $env(NB_SELFTEST_NOISE) eq "1"} { set noise 1 }
set muted 0
set kline "link_elf_ctf_get(175): module /System/Library/Extensions/IntelEM.kext/Contents/MacOS/IntelEM has no .SUNW_ctf section"
# out <line> — one line of command output, with a kernel line spliced into
# its middle while the console is noisy and unmuted.
proc out {line} {
    global noise muted kline
    if {$noise && !$muted && [string length $line] > 1} {
        set h [expr {[string length $line] / 2}]
        sayraw "[string range $line 0 [expr {$h - 1}]]$kline\r\n[string range $line $h end]\r\n"
    } else {
        say $line
    }
}
proc readline {} {
    set line [gets stdin]
    if {[eof stdin]} { exit 0 }
    return [string trim $line]
}

# ----------------------------------------------------------------- the plan --
set plan_s1 {}
set plan_s2 {}
if {[info exists env(NB_SELFTEST_MARKERS)] && [file exists $env(NB_SELFTEST_MARKERS)]} {
    set fh [open $env(NB_SELFTEST_MARKERS) r]
    while {[gets $fh line] >= 0} {
        if {[string trim $line] eq ""} continue
        lassign [split [string trim $line]] kind marker owner
        if {$owner eq "nextbsd-kernel-extensions"} {
            lappend plan_s2 [list $kind $marker]
        } else {
            lappend plan_s1 [list $kind $marker]
        }
    }
    close $fh
}

proc emit_plan {planvar} {
    upvar 1 $planvar plan
    global mode
    set ok 0; set fail 0; set skip 0
    foreach entry $plan {
        lassign $entry kind marker
        if {$mode eq "deadend" && [expr {$ok + $fail + $skip}] >= 1} {
            exit 0
        }
        # In `ok` mode the plan's single FAIL line (the failure target) passes.
        if {$kind eq "FAIL" && $mode ne "fail"} { set kind OK }
        if {$kind eq "FAIL"} {
            # The reason arrives after the marker, in a later write, as it
            # does on a real serial console: the harness must still log it.
            sayraw "$marker-FAIL"; after 300; say ": mock reason"; incr fail
        } elseif {$kind eq "SKIP"} {
            out "$marker-SKIP"; incr skip
        } else {
            out "$marker-OK"; incr ok
        }
    }
    if {$mode eq "nosummary"} { return }
    out "NEXTBSD-TEST-SUMMARY ok=$ok fail=$fail skip=$skip"
}

# ----------------------------------------------------------------- the boot --
set loader efi
if {[info exists env(NB_SELFTEST_LOADER)] && $env(NB_SELFTEST_LOADER) ne ""} {
    set loader $env(NB_SELFTEST_LOADER)
}
say "    Reading loader env vars from /efi/freebsd/loader.env"
say "FreeBSD/amd64 EFI loader, Revision 3.0"
if {$loader eq "env"} {
    say "   Console: comconsole (0x800)"
} else {
    say "   Console: efi (0x20000000)"
}
say "Loading /boot/loader.conf"
say {Hit [Enter] to boot immediately, or any other key for command prompt.}

if {$loader eq "env"} {
    say {Booting [/boot/kernel/kernel] in 2 seconds...}
} else {
    sayraw "OK "
    set dropped 0
    while {1} {
        set line [readline]
        if {[string match "*boot -v" $line] && $loader eq "dropdash" && !$dropped} {
            set dropped 1
            say "Loading kernel..."
            say "Failed to load kernel 'v'"
            say "can't load 'kernel'"
            sayraw "OK "
            continue
        }
        if {[string match "*boot -v" $line] || $line eq "boot"} { break }
        say "OK $line"
        sayraw "OK "
    }
    say {Booting [/boot/kernel/kernel]}
}
say "---<<BOOT>>---"
say "Copyright (c) 1992-2025 The FreeBSD Project."
say "early-init: sethostname('selftest')"
say "early-init: opened /dev/klog (kernel.log_open=1; console quiet)"
say "NextBSD/$arch (selftest) (console)"
after 300

# The login: path (deterministic and fast for the selftest; the automatic-
# login path takes the 8-minute wait and is covered by the production boots).
say "login:"
set line [readline]                     ;# admin
if {[string match "set *" $line] || [string match "boot*" $line] || $line eq ""} {
    # Keystrokes meant for a loader the guest has already left (the env
    # loader autobooted): the harness typed when it must not have.
    say "mock-guest: loader input after autoboot: '$line'"
    exit 0
}
say "Password:"
set line [readline]                     ;# empty
if {$noise} {
    # kextd still loading drivers as the login completes: kernel text right
    # behind the prompt, in the same write.
    sayraw "admin@selftest ~ % \033\[?2004h$kline\r\n"
} else {
    prompt
}
set line [readline]                     ;# the r() wrapper definition
prompt

while {1} {
    set line [readline]
    if {$line eq "" || [string match "r()*" $line]} {
        prompt
    } elseif {[string match "r sysctl kern.consmute=1*" $line]} {
        set muted 1
        out "NB-QUIET-DONE"
        prompt
    } elseif {[string match "*freebsd-launchd-mach*" $line]} {
        emit_plan plan_s1
        prompt
    } elseif {[string match "*iokit*" $line]} {
        emit_plan plan_s2
        prompt
    } elseif {[string match "*NB-SHELL*READY*" $line]} {
        out "NB-SHELL-READY"
        prompt
    } elseif {[string match "*NB-END-STATE*" $line]} {
        out "NB-END-STATE"
        prompt
    } elseif {[string match "*NB-HOLD*" $line]} {
        # The end-state hold heartbeat (nextbsd#428): answer once; the harness
        # then watches for a reset. A stable mock stays up, so it never emits
        # the reset signals the hold fails on.
        out "NB-HOLD"
        prompt
    } elseif {[string match "*shutdown*" $line]} {
        if {[string match "*kern.consmute=0*" $line]} { set muted 0 }
        if {$muted} {
            # A muted console would hide the shutdown's kernel lines, which
            # teardown.exp.inc gates on; the harness must unmute first.
            # Answered as the wrong outcome, so the case fails (rc 1).
            say "mock-guest: shutdown with the kernel console still muted"
            say "Rebooting system now..."
            exit 0
        }
        if {$mode eq "reboot"} {
            say "Rebooting system now..."
            exit 0
        }
        say "Waiting (max 60 seconds) for system process \"login\" to stop"
        say "Syncing disks..."
        say "All buffers synced."
        say "Uptime:  0 day  0:02,  2 users,  load average: 0.00, 0.00, 0.00"
        say "Powering system off"
        after 500
        exit 0
    } else {
        say "mock-guest: unhandled input: $line"
        prompt
    }
}
