#!/usr/bin/env bash
# Stands in for `kmscon` during first-boot owner setup, and only there:
# installed as /usr/local/lib/omarchy-wsl/kmscon-stand-in/kmscon, a directory
# that is on PATH only for the one omarchy-provision-owner run wsl/oobe.sh
# starts. The real kmscon package stays installed and untouched.
#
# Why (full account in docs/install-audit.md, "First boot under kmscon"):
# from Omarchy 4.6, omarchy-provision-owner's main() draws the whole setup
# form inside kmscon, via install/provisioning/kmscon.sh's omarchy_kmscon,
# which execs `kmscon ... --login -- <setup command>`. kmscon needs a real VT
# and a KMS display; WSL2 has neither, so it never draws and never exits
# ("video_drm2d: driver does not support dumb buffers", "seat: cannot create
# video device /dev/dri/card0"). Under WSL the terminal the form needs
# already exists: the one WSL's own launcher opened for oobe.command. This
# runs the setup command in that terminal instead, so the real, unmodified
# omarchy-provision-owner keeps everything else it does around kmscon: its
# relaunch loop when the language or keyboard changes (exit 75 + its resume
# file), its retry prompt, and its root-shell fallback.
#
# kmscon's own options (VT, fonts, palette, XKB layout) are about drawing on
# a console and are ignored: Windows' terminal does the drawing and the
# keyboard layout. omarchy_kmscon has already exported OMARCHY_KMSCON=1,
# OMARCHY_KMSCON_XKB and OMARCHY_KMSCON_FACE before calling this, exactly as
# setup expects to find them inside kmscon.
set -uo pipefail

while (($#)) && [[ $1 != -- ]]; do
  shift
done
if (($# < 2)); then
  echo "omarchy-wsl kmscon stand-in: no command after --" >&2
  exit 2
fi
shift

# omarchy_kmscon sends kmscon's own output to its log (stdout/stderr), which
# is right for kmscon but would hide the form: kmscon gives the command it
# runs its own terminal. Here that terminal is the controlling one.
echo "omarchy-wsl kmscon stand-in: running $* in $(tty 2>/dev/null || echo '?') (no kmscon under WSL2)" >&2
exec "$@" </dev/tty >/dev/tty 2>/dev/tty
