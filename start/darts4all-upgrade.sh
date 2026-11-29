#!/usr/bin/env bash
# darts4all – Upgrade fuer bestehende Boards.
# Normal per Doppelklick auf "darts4all Upgrade" (startet dieses Programm mit --fenster).
# Im Terminal geht es auch, eine Zeile:   curl -fsSL <Adresse>/start/darts4all-upgrade.sh | sudo bash
# Copyright (c) darts4all. Alle Rechte vorbehalten. Nur fuer Geraete von darts4all.
set -uo pipefail
BASE="${D4A_START_BASE:-https://updates.darts4all.net}"; KEYFP="cb4a13092e1d115327570adbf98769d3f508916784b81d8504b4855c778dfb41"; TEST="${D4A_START_TEST:-}"

# ---- Fenster-Modus: laeuft als normaler Benutzer. Drei Stufen, jede mit Rueckmeldung an den Kunden:
# ----   1. eigenes Fenster (Python/GTK)   2. einfache Fenster (yad/zenity)   3. Terminal
if [ "${1:-}" = "--fenster" ]; then
  T="darts4all Upgrade"
  terminal() { exec xfce4-terminal --hold -T "$T" -e "sudo bash '$0'" 2>/dev/null || exec x-terminal-emulator -e sudo bash "$0"; }
  [ -n "${DISPLAY:-}" ] || terminal
  command -v "${D4A_PKEXEC:-pkexec}" >/dev/null 2>&1 || terminal        # ohne Passwort-Fenster des Systems: Terminal
  if [ -z "${D4A_NO_GTK:-}" ] && python3 -I -c 'import gi; gi.require_version("Gtk", "3.0"); from gi.repository import Gtk' 2>/dev/null; then
    G="$(mktemp --suffix=.py)"; trap 'rm -f "$G"' EXIT
    cat > "$G" <<'GUIEOF'
# darts4all – Fenster fuer das Upgrade bestehender Boards (D-045).
# Wird von starter-build.sh in das Startprogramm eingebettet und dort als normaler Benutzer gestartet:
#   python3 -I gui.py <Pfad des Startprogramms>
# Ein Fenster, vier Ansichten: Code eingeben -> Upgrade laeuft -> Fertig / Fehler.
# Es startet das Startprogramm mit Verwalterrechten (pkexec, Passwort-Fenster des Systems) und liest
# dessen Meldungen: "@d4a schritt N", "@d4a fehler ART|Text", "@d4a fertig".
# Copyright (c) darts4all. Alle Rechte vorbehalten.
import os
import shlex
import subprocess
import sys
import threading
import time

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, GLib, Gtk  # noqa: E402

STARTER = sys.argv[1] if len(sys.argv) > 1 else ""
PKEXEC = shlex.split(os.environ.get("D4A_PKEXEC", "pkexec"))
AUTOTEST = os.environ.get("D4A_GUI_AUTOTEST", "")      # nur Testreihe: Code, der von selbst eingegeben wird
RESULT = os.environ.get("D4A_GUI_RESULT", "")          # nur Testreihe: Datei fuer das Ergebnis
SHOT = os.environ.get("D4A_GUI_SHOT", "")              # nur fuer Bilder: Ansicht direkt zeigen
ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
CODELEN = 16

CSS = b"""
window { background-color: #0c0c1d;
  background-image: linear-gradient(180deg, #1d1a4a 0%, #0c0c1d 60%); }
label { color: #f5f5f9; }
.brand { font-size: 15px; font-weight: 800; color: #8f8ad9; letter-spacing: 2px; }
.h1 { font-size: 28px; font-weight: 800; }
.sub { font-size: 16px; color: #a4a4c4; }
.card { background-color: #17172f; border: 1px solid #2b2b4f; border-radius: 18px; padding: 22px; }
.note { font-size: 14px; color: #a4a4c4; }
.foot { font-size: 13px; color: #7d7da3; }
.err { background-color: #3a1620; border: 1px solid #7f1d2d; border-radius: 12px; padding: 12px 14px; }
.err label { color: #fca5a5; font-size: 15px; }
.okbig { color: #34d399; font-size: 56px; font-weight: 800; }
.errbig { color: #fca5a5; font-size: 56px; font-weight: 800; }
entry { background-color: #ffffff; color: #111127; border: 2px solid #7168f3; border-radius: 12px;
  padding: 12px 14px; font-size: 22px; font-family: monospace; font-weight: 700; caret-color: #5248e5; }
button { background-image: none; box-shadow: none; text-shadow: none; border-radius: 12px;
  padding: 12px 26px; font-size: 16px; font-weight: 800; }
button.pri { background-image: linear-gradient(135deg, #7168f3, #5248e5); background-color: #7168f3; border: none; }
button.pri:hover { background-image: linear-gradient(135deg, #837bf7, #5f55ee); }
button.pri:disabled { background-image: none; background-color: #3a3870; }
button.pri label { color: #ffffff; }
button.pri:disabled label { color: #9a98c8; }
button.sec { background-color: #1f1f3d; border: 1px solid #2b2b4f; }
button.sec:hover { background-color: #2a2a52; }
button.sec label { color: #e6e3ff; }
.step { font-size: 16px; color: #7d7da3; }
.stepnow { font-size: 16px; color: #f5f5f9; font-weight: 700; }
.stepok { font-size: 16px; color: #34d399; }
.dot { font-size: 16px; color: #4a4a78; }
.dotnow { font-size: 16px; color: #8f8ad9; }
.dotok { font-size: 16px; color: #34d399; }
progressbar trough { background-color: #23234a; border: none; border-radius: 6px; min-height: 8px; }
progressbar progress { background-image: linear-gradient(90deg, #7168f3, #8f8ad9); border: none;
  border-radius: 6px; min-height: 8px; }
"""

STEPS = ["Passwort des Boards bestätigen", "Verbindung und Code prüfen", "Upgrade laden", "Upgrade einrichten"]

# Was der Kunde bei welcher Fehlerart tun kann: (Ueberschrift, Rat, Knopf "noch einmal"?, zurueck zum Code?)
KINDS = {
    "code":        ("Der Code passt nicht", "Bitte den Code noch einmal genau abtippen.", True, True),
    "netz":        ("Keine Verbindung", "Bitte prüfen, ob das Board im Internet ist, und noch einmal versuchen.", True, False),
    "download":    ("Download unterbrochen", "Bitte in ein paar Minuten noch einmal versuchen.", True, False),
    "passwort":    ("Passwort nicht bestätigt", "Das Passwort des Boards wurde nicht eingegeben oder war falsch.", True, False),
    "datei":       ("Die Datei konnte nicht geprüft werden", "Bitte bei darts4all melden.", False, False),
    "einrichtung": ("Das Upgrade wurde nicht abgeschlossen", "Dein Board läuft weiter wie bisher. Bitte bei darts4all melden.", True, False),
    "programm":    ("Das Upgrade konnte nicht starten", "Bitte bei darts4all melden.", False, False),
}


def lbl(text, cls, wrap=True, xalign=0.0):
    w = Gtk.Label(label=text)
    w.set_xalign(xalign)
    w.set_line_wrap(wrap)
    w.set_max_width_chars(48)
    w.get_style_context().add_class(cls)
    return w


def btn(text, cls, cb):
    b = Gtk.Button(label=text)
    b.get_style_context().add_class(cls)
    b.connect("clicked", lambda *_: cb())
    return b


def norm(text):
    return "".join(c for c in text.upper().replace("O", "0").replace("I", "1").replace("L", "1") if c in ALPHABET)[:CODELEN]


class Win(Gtk.Window):
    def __init__(self):
        super().__init__(title="darts4all Upgrade")
        self.set_default_size(560, 430)
        self.set_resizable(False)
        self.set_position(Gtk.WindowPosition.CENTER)
        self.set_border_width(26)
        self.running = False
        self.step = 0
        self.state = "code"
        self.detail = ""
        self.t0 = 0.0
        self.connect("delete-event", self.on_close)
        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14)
        self.add(root)
        root.pack_start(lbl("DARTS4ALL", "brand"), False, False, 0)
        self.stack = Gtk.Stack()
        self.stack.set_transition_type(Gtk.StackTransitionType.CROSSFADE)
        root.pack_start(self.stack, True, True, 0)
        self.stack.add_named(self.page_code(), "code")
        self.stack.add_named(self.page_run(), "run")
        self.stack.add_named(self.page_done(), "done")
        self.stack.add_named(self.page_err(), "err")

    # ---- Ansicht 1: Code
    def page_code(self):
        p = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        p.pack_start(lbl("Upgrade für dein Board", "h1"), False, False, 0)
        p.pack_start(lbl("Bitte gib deinen Upgrade-Code ein. Er steht in der Nachricht von darts4all.", "sub"), False, False, 0)
        card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        card.get_style_context().add_class("card")
        self.entry = Gtk.Entry()
        self.entry.set_placeholder_text("XXXX-XXXX-XXXX-XXXX")
        self.entry.set_max_length(19)
        self.entry.set_alignment(0.5)
        self.entry.connect("changed", self.on_code)
        self.entry.connect("activate", lambda *_: self.next.get_sensitive() and self.start())
        card.pack_start(self.entry, False, False, 0)
        self.hint = lbl("16 Zeichen. Groß- oder Kleinschreibung ist egal.", "note")
        card.pack_start(self.hint, False, False, 0)
        p.pack_start(card, False, False, 0)
        self.code_err = Gtk.Box()
        self.code_err.get_style_context().add_class("err")
        self.code_err_l = lbl("", "x")
        self.code_err.pack_start(self.code_err_l, True, True, 0)
        self.code_err.set_no_show_all(True)
        p.pack_start(self.code_err, False, False, 0)
        row = Gtk.Box(spacing=12)
        row.pack_end(self._mk_next(), False, False, 0)
        row.pack_end(btn("Abbrechen", "sec", self.quit), False, False, 0)
        p.pack_end(row, False, False, 0)
        return p

    def _mk_next(self):
        self.next = btn("Weiter", "pri", self.start)
        self.next.set_sensitive(False)
        return self.next

    def on_code(self, *_):
        raw = norm(self.entry.get_text())
        nice = "-".join(raw[i:i + 4] for i in range(0, len(raw), 4))
        if nice != self.entry.get_text():
            self.entry.handler_block_by_func(self.on_code)
            self.entry.set_text(nice)
            self.entry.handler_unblock_by_func(self.on_code)
            # Schreibmarke ans Ende – aber erst nach diesem Tastendruck: setzt man sie sofort, stellt GTK sie
            # danach wieder an die alte Stelle, und die naechsten Zeichen landen vorn (Befund am Testgeraet)
            GLib.idle_add(self.entry.set_position, -1)
        self.next.set_sensitive(len(raw) == CODELEN)
        self.hint.set_text("16 Zeichen. Groß- oder Kleinschreibung ist egal." if len(raw) < CODELEN else "Passt. Weiter mit „Weiter“ oder Enter.")

    # ---- Ansicht 2: laeuft
    def page_run(self):
        p = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        p.pack_start(lbl("Upgrade läuft", "h1"), False, False, 0)
        p.pack_start(lbl("Bitte das Board nicht ausschalten und dieses Fenster offen lassen.", "sub"), False, False, 0)
        card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        card.get_style_context().add_class("card")
        self.rows = []
        for s in STEPS:
            r = Gtk.Box(spacing=12)
            d = lbl("○", "dot", wrap=False)
            t = lbl(s, "step")
            r.pack_start(d, False, False, 0)
            r.pack_start(t, True, True, 0)
            card.pack_start(r, False, False, 0)
            self.rows.append((d, t))
        self.bar = Gtk.ProgressBar()
        card.pack_start(self.bar, False, False, 6)
        self.info = lbl("", "note")                       # was gerade geschieht ("@d4a info …")
        card.pack_start(self.info, False, False, 0)
        p.pack_start(card, False, False, 0)
        self.run_note = lbl("", "foot")
        p.pack_start(self.run_note, False, False, 0)
        return p

    def set_step(self, n):
        self.step = n
        for i, (d, t) in enumerate(self.rows):
            for w, pre in ((d, "dot"), (t, "step")):
                c = w.get_style_context()
                for k in ("", "now", "ok"):
                    c.remove_class(pre + k)
                c.add_class(pre + ("ok" if i < n else "now" if i == n else ""))
            d.set_text("✓" if i < n else "●" if i == n else "○")

    def tick(self):
        if not self.running:
            return False
        self.bar.pulse()
        s = int(time.time() - self.t0)
        if self.step == 0:
            self.run_note.set_text("Es öffnet sich ein Fenster für das Passwort des Boards.")
        elif s < 90:
            self.run_note.set_text("Das dauert meist ein paar Minuten.")
        else:
            self.run_note.set_text("Läuft seit %d Minuten. Das ist in Ordnung, bitte weiter warten." % (s // 60))
        return True

    # ---- Ansicht 3: fertig
    def page_done(self):
        p = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        p.pack_start(lbl("✓", "okbig", xalign=0.5), False, False, 6)
        p.pack_start(lbl("Fertig!", "h1", xalign=0.5), False, False, 0)
        t = lbl("Dein Board hat jetzt den neuen Stand.\nKünftige Updates holt es von selbst, du musst nichts mehr tun.", "sub", xalign=0.5)
        t.set_justify(Gtk.Justification.CENTER)
        p.pack_start(t, False, False, 0)
        self.done_note = lbl("", "note", xalign=0.5)
        self.done_note.set_justify(Gtk.Justification.CENTER)
        p.pack_start(self.done_note, False, False, 0)
        row = Gtk.Box()
        row.pack_end(btn("Schließen", "pri", self.quit), False, False, 0)
        p.pack_end(row, False, False, 0)
        return p

    # ---- Ansicht 4: Fehler
    def page_err(self):
        p = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        self.err_h = lbl("", "h1")
        p.pack_start(self.err_h, False, False, 0)
        box = Gtk.Box()
        box.get_style_context().add_class("err")
        self.err_t = lbl("", "x")
        box.pack_start(self.err_t, True, True, 0)
        p.pack_start(box, False, False, 0)
        self.err_adv = lbl("", "sub")
        p.pack_start(self.err_adv, False, False, 0)
        self.err_safe = lbl("An deinem Board wurde nichts verändert.", "note")
        p.pack_start(self.err_safe, False, False, 0)
        self.err_det = lbl("", "foot")
        self.err_det.set_selectable(True)
        p.pack_start(self.err_det, False, False, 0)
        row = Gtk.Box(spacing=12)
        self.retry = btn("Noch einmal versuchen", "pri", self.on_retry)
        row.pack_end(self.retry, False, False, 0)
        row.pack_end(btn("Schließen", "sec", self.quit), False, False, 0)
        p.pack_end(row, False, False, 0)
        return p

    def show_err(self, kind, text):
        head, adv, can_retry, to_code = KINDS.get(kind, KINDS["programm"])
        self.state = "err:" + kind
        self.to_code = to_code
        if to_code:                      # Code-Fehler: zurueck zur Eingabe, Meldung direkt dort
            self.code_err_l.set_text((text or head) + " " + adv)
            self.code_err.show()
            self.code_err_l.show()
            self.stack.set_visible_child_name("code")
            self.entry.grab_focus()
            return
        self.err_h.set_text(head)
        self.err_t.set_text(text or head)
        self.err_adv.set_text(adv)
        self.err_det.set_text(("Hinweis für darts4all: " + self.detail[:160]) if self.detail and kind in ("einrichtung", "programm", "datei") else "")
        self.retry.set_visible(can_retry)
        self.retry.set_no_show_all(not can_retry)
        self.stack.set_visible_child_name("err")

    def on_retry(self):
        self.start()

    # ---- Ablauf
    def start(self):
        code = norm(self.entry.get_text())
        if len(code) != CODELEN or self.running:
            return
        self.code_err.hide()
        self.running, self.state, self.detail, self.t0 = True, "run", "", time.time()
        self.result = None
        self.reboot = False
        self.info.set_text("")
        self.set_step(0)
        self.stack.set_visible_child_name("run")
        GLib.timeout_add(120, self.tick)
        threading.Thread(target=self.work, args=(code,), daemon=True).start()

    def work(self, code):
        res = ("programm", "")
        try:
            pr = subprocess.Popen(PKEXEC + ["bash", STARTER, code, "--gui"], stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, text=True, errors="replace")
            for line in pr.stdout:
                line = line.rstrip("\n")
                if line.startswith("@d4a schritt "):
                    n = line.split()[-1]
                    if n.isdigit():
                        GLib.idle_add(self.set_step, int(n))
                elif line.startswith("@d4a fehler "):
                    kind, _, text = line[len("@d4a fehler "):].partition("|")
                    res = (kind.strip(), text.strip())
                elif line.startswith("@d4a fertig"):
                    res = ("ok", "")
                elif line.startswith("@d4a info "):
                    GLib.idle_add(self.info.set_text, line[len("@d4a info "):].strip()[:90])
                elif line.startswith("@d4a neustart"):
                    self.reboot = True
                elif line.startswith("@d4a detail "):
                    self.detail = line[len("@d4a detail "):].strip()
            rc = pr.wait()
            if rc in (126, 127) and res[0] == "programm":
                res = ("passwort", "")
            elif rc != 0 and res[0] == "ok":
                res = ("programm", "")
            elif rc == 0 and res[0] != "ok":
                res = ("programm", "")
        except Exception as e:  # pkexec fehlt o. ae.
            self.detail = str(e)
        GLib.idle_add(self.finish, res)

    def finish(self, res):
        self.running = False
        kind, text = res
        if kind == "ok":
            self.state = "done"
            self.set_step(len(STEPS))
            if getattr(self, "reboot", False):
                self.done_note.set_text("Das Board startet in einer Minute von selbst neu. Danach ist alles bereit.")
            self.stack.set_visible_child_name("done")
        else:
            self.show_err(kind, text)
        if RESULT:
            with open(RESULT, "w") as f:
                f.write(self.state + "\n")
            GLib.timeout_add(200, self.quit)
        return False

    def on_close(self, *_):
        if self.running and self.step > 0:
            self.run_note.set_text("Das Upgrade läuft noch. Bitte warten, bis es fertig ist.")
            return True
        return False

    def quit(self):
        if self.running and self.step > 0:
            return False
        Gtk.main_quit()
        return False


def main():
    prov = Gtk.CssProvider()
    prov.load_from_data(CSS)
    Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), prov, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
    w = Win()
    w.connect("destroy", lambda *_: Gtk.main_quit())
    w.show_all()
    w.entry.grab_focus()
    if SHOT:                                  # nur fuer Bilder
        w.entry.set_text("K7QM-2XHD-9TRA-4EWB")
        if SHOT == "run":
            w.running, w.t0 = True, time.time() - 20
            w.set_step(2)
            w.stack.set_visible_child_name("run")
            GLib.timeout_add(120, w.tick)
        elif SHOT == "done":
            w.stack.set_visible_child_name("done")
        elif SHOT.startswith("err:"):
            w.show_err(SHOT[4:], {"code": "Dieser Code ist nicht bekannt oder wurde schon gesperrt.",
                                  "netz": "Keine Verbindung zu darts4all."}.get(SHOT[4:], ""))
    if AUTOTEST:
        w.entry.set_text(AUTOTEST)
        GLib.timeout_add(150, lambda: (w.start(), False)[1])
        GLib.timeout_add(60000, Gtk.main_quit)
    Gtk.main()


if __name__ == "__main__":
    main()
GUIEOF
    python3 -I "$G" "$0" && exit 0
    # das eigene Fenster ist abgestuerzt: weiter mit den einfachen Fenstern
  fi
  DLG="$(command -v yad || command -v zenity || true)"; [ -n "$DLG" ] || terminal
  case "$DLG" in *yad) BOK="--button=OK:0"; BWE="--button=Abbrechen:1 --button=Weiter:0"; PARG="--no-buttons" ;; *) BOK=""; BWE=""; PARG="--no-cancel" ;; esac
  info() { "$DLG" --info  --title="$T" --width=420 $BOK --text="$1" 2>/dev/null; }
  err()  { "$DLG" --error --title="$T" --width=420 $BOK --text="$1" 2>/dev/null; }
  hinweis="Bitte deinen Upgrade-Code eingeben.\nEr steht in der Nachricht von darts4all und sieht so aus: XXXX-XXXX-XXXX-XXXX"
  n=0
  while :; do
    c="$("$DLG" --entry --title="$T" --width=420 $BWE --text="$hinweis" 2>/dev/null)" || exit 0     # Abbrechen
    c="$(printf '%s' "$c" | tr -d ' \n-' | tr 'a-z' 'A-Z' | tr 'OIL' '011')"
    [ ${#c} -eq 16 ] && break
    n=$((n + 1)); [ "$n" -ge 5 ] && exit 0
    hinweis="Der Code hat 16 Zeichen. Bitte noch einmal genau abtippen.\nForm: XXXX-XXXX-XXXX-XXXX"
  done
  L="$(mktemp)"; trap 'rm -f "$L" "${G:-}"' EXIT
  ${D4A_PKEXEC:-pkexec} bash "$0" "$c" 2>&1 | tee "$L" | sed -u -n 's/^  \([A-Za-zÄÖÜ].*\)$/# \1/p' \
    | "$DLG" --progress --pulsate --auto-close $PARG --title="$T" --width=420 \
             --text="Upgrade läuft. Bitte das Board nicht ausschalten." 2>/dev/null
  rc="${PIPESTATUS[0]}"
  if [ "$rc" = 0 ] && grep -q '^  FERTIG' "$L"; then
    info "Fertig!\n\nDein Board hat jetzt den neuen Stand und holt künftige Updates von selbst."
  elif [ "$rc" = 126 ] || [ "$rc" = 127 ]; then
    err "Das Passwort des Boards wurde nicht eingegeben oder war falsch.\n\nEs wurde nichts verändert. Bitte noch einmal doppelklicken."
  else
    m="$(grep -E '^  [A-Za-zÄÖÜ]' "$L" | grep -vE 'wird geprüft|wird geladen|wird eingerichtet|darts4all - Upgrade' | sed 's/^  //' | tail -n 3 | tr '\n' ' ')"
    err "${m:-Das Upgrade konnte nicht gestartet werden.}\n\nBitte bei darts4all melden."
  fi
  exit 0
fi

# ---- Arbeits-Modus: braucht Verwalterrechte. Aufruf:  <Code> [--gui]
GUI=""; [ "${2:-}" = "--gui" ] && GUI=1
say()  { printf '\n  %s\n' "$*"; }
mark() { [ -z "$GUI" ] || printf '@d4a %s\n' "$*"; }                     # Meldungen fuer das Fenster
ende() { mark "fehler $1|$2"; say "$2"; say "Es wurde nichts verändert."; echo; exit 1; }   # ende <Art> <Text>

printf '\n  ==============================================\n   darts4all - Upgrade für dein Board\n  ==============================================\n'
[ -n "$TEST" ] || [ "$(id -u)" -eq 0 ] || ende programm "Bitte mit sudo starten (genau die Zeile aus der Anleitung)."
for t in curl openssl tar sha256sum python3; do command -v "$t" >/dev/null || ende programm "Auf diesem Gerät fehlt das Programm $t."; done
W="$(mktemp -d "${D4A_START_TMP:-/run}/d4a-upgrade.XXXXXX")" || ende programm "Kein Arbeitsordner."
chmod 700 "$W"; trap 'rm -rf "$W"' EXIT
cat > "$W/pub" <<'PUBEOF'
-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEA1QG1aMdcSQwydFMNHbUgafdQfT4F4oPWLjbGm0MKQEs=
-----END PUBLIC KEY-----
PUBEOF

CODE="${1:-}"
# Eingabe immer von der Tastatur: bei "curl … | sudo bash" ist die Standardeingabe das Programm selbst
if [ -z "$CODE" ]; then
  say "Bitte deinen Upgrade-Code eingeben (Form XXXX-XXXX-XXXX-XXXX):"; printf '  > '
  if [ -t 0 ]; then read -r CODE; else read -r CODE < /dev/tty || ende programm "Keine Tastatur-Eingabe möglich. Bitte so starten:  sudo bash darts4all-upgrade.sh"; fi
fi
CODE="$(printf '%s' "$CODE" | tr -d ' \n-' | tr 'a-z' 'A-Z' | tr 'OIL' '011')"
[ ${#CODE} -eq 16 ] || ende code "Der Code hat 16 Zeichen."

# ---- Von der Sitzung loesen: die eigentliche Arbeit laeuft als eigener Systemdienst weiter, auch wenn das
# ---- Fenster, das Terminal oder die ganze Anmeldung am Bildschirm endet (Befund Test 24). Dieses Programm
# ---- liest dann nur noch mit. Startet der Kunde ein zweites Mal, haengt er sich an den laufenden Umbau.
UNIT=d4a-upgrade; ULOG=/run/d4a-upgrade.log; URC=/run/d4a-upgrade.rc
if [ -z "$TEST" ] && [ -z "${D4A_IN_UNIT:-}" ] && [ -f "$0" ] && command -v systemd-run >/dev/null 2>&1; then
  if ! systemctl is-active --quiet "$UNIT.service"; then
    systemctl reset-failed "$UNIT.service" >/dev/null 2>&1
    install -m 700 "$0" /run/d4a-upgrade.sh && rm -f "$URC" && ( umask 077; : > "$ULOG" ) \
      && systemd-run --quiet --unit="$UNIT" --description="darts4all Upgrade" --setenv=D4A_IN_UNIT=1 \
           -p StandardOutput="append:$ULOG" -p StandardError="append:$ULOG" \
           /bin/bash -c 'bash /run/d4a-upgrade.sh "$1" --gui; echo $? > /run/d4a-upgrade.rc' _ "$CODE" \
      || ende programm "Das Upgrade konnte nicht gestartet werden."
  fi
  zeige() { while IFS= read -r z; do
      if [ -n "$GUI" ]; then printf '%s\n' "$z"; else
        case "$z" in "@d4a info "*) printf '    - %s\n' "${z#@d4a info }" ;; "@d4a "*) ;; *) printf '%s\n' "$z" ;; esac; fi; done; }
  # Ende: massgeblich ist die Ergebnis-Datei. "Dienst nicht aktiv" allein zaehlt erst nach 30 Sekunden am
  # Stueck: waehrend des Umbaus laedt sich der Dienste-Verwalter des Systems neu (daemon-reexec) und antwortet
  # dann kurz nicht – das wurde frueher als Ende gewertet und als Fehler gemeldet, obwohl der Umbau lief (Test 30).
  n=0; ende_in=0; weg=0
  while :; do
    t="$(wc -l < "$ULOG" 2>/dev/null || echo 0)"
    if [ "$t" -gt "$n" ]; then sed -n "$((n + 1)),${t}p" "$ULOG" | zeige; n="$t"; fi
    [ "$ende_in" = 1 ] && break
    if [ -e "$URC" ]; then ende_in=1; sleep 1; continue; fi                    # fertig: noch einmal lesen
    if systemctl is-active --quiet "$UNIT.service" 2>/dev/null; then weg=0; else weg=$((weg + 1)); fi
    [ "$weg" -ge 30 ] && { ende_in=1; continue; }
    sleep 1
  done
  rc="$(cat "$URC" 2>/dev/null || echo 1)"; case "$rc" in ''|*[!0-9]*) rc=1 ;; esac
  exit "$rc"
fi
# Geladen wird nur ueber HTTPS (die Testreihe nutzt einen lokalen Server ohne)
PROTO='=https'; [ -z "$TEST" ] || PROTO='=https,http'
# get <Pfad> <Datei> <Hoechstgroesse>: Rueckgabe 0 ok, 22 gibt es nicht (404), sonst keine Verbindung
get() { curl -fsSL --proto "$PROTO" --proto-redir "$PROTO" --connect-timeout 20 --max-time 180 --retry 2 --retry-delay 3 --max-filesize "$3" -o "$W/$2" "$BASE/$1" 2>/dev/null; }

mark "schritt 1"; say "Verbindung wird geprüft ..."
get "start/stage1.enc.sig" sig 1000 || ende netz "Keine Verbindung zu darts4all. Ist das Board im Internet?"
# Kennung der Code-Datei und ihr Schluessel: eine langsame Ableitung aus dem Code (dauert ein paar Sekunden)
read -r ID CKEY <<ABLEOF
$(D4A_CODE="$CODE" python3 -I -c 'import hashlib, os
d = hashlib.pbkdf2_hmac("sha256", os.environ["D4A_CODE"].encode(), b"d4a-code-v2", 1000000, 48).hex()
print(d[:32], d[32:])' 2>/dev/null)
ABLEOF
[ ${#ID} -eq 32 ] && [ ${#CKEY} -eq 64 ] || ende programm "Der Code konnte nicht geprüft werden."
get "codes/$ID.enc" code 1000; rc=$?
[ "$rc" = 0 ] || { [ "$rc" = 22 ] && ende code "Dieser Code ist nicht bekannt oder wurde schon gesperrt."; ende netz "Die Verbindung zu darts4all ist abgebrochen."; }
D4A_CODE="$CKEY" openssl enc -d -aes-256-cbc -pbkdf2 -iter 1000 -pass env:D4A_CODE -in "$W/code" -out "$W/k1" 2>/dev/null \
  || ende code "Der Code passt nicht."
( umask 077; sed -n 's/^D4AKEY1 \([0-9a-f]\{64\}\)$/\1/p' "$W/k1" > "$W/bundle.key" ); rm -f "$W/k1" "$W/code"
[ "$(tr -d '\n' < "$W/bundle.key" | sha256sum | cut -d' ' -f1)" = "$KEYFP" ] || ende code "Der Code passt nicht."

mark "schritt 2"; say "Upgrade wird geladen ..."
get "start/stage1.enc" stage1.enc 5000000 || ende download "Der Download wurde unterbrochen."
openssl pkeyutl -verify -pubin -inkey "$W/pub" -rawin -in "$W/stage1.enc" -sigfile "$W/sig" >/dev/null 2>&1 \
  || ende datei "Die geladene Datei ist nicht von darts4all (Signatur ungültig)."
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass "file:$W/bundle.key" -in "$W/stage1.enc" -out "$W/s.tar.gz" 2>/dev/null \
  || ende datei "Die geladene Datei lässt sich nicht öffnen."
if tar -tzf "$W/s.tar.gz" | grep -qE '(^/|(^|/)\.\.(/|$))'; then ende datei "Die geladene Datei ist fehlerhaft."; fi
mkdir "$W/s" && tar -xzf "$W/s.tar.gz" -C "$W/s" --no-same-owner || ende datei "Die geladene Datei lässt sich nicht entpacken."
[ -f "$W/s/start.sh" ] || ende datei "Die geladene Datei ist unvollständig."

mark "schritt 3"; say "Upgrade wird eingerichtet (das kann einige Minuten dauern, bitte nicht ausschalten) ..."
# Meldungen der Einrichtung: "@d4a info Text" ist Fortschritt (im Terminal als normale Zeile)
( cd "$W/s" && D4A_BUNDLE_KEY="$W/bundle.key" bash ./start.sh "$BASE" ) 2>&1 | while IFS= read -r z; do
  case "$z" in "@d4a "*|"") ;; *) printf '%s\n' "$z" > "$W/letzte" ;; esac     # letzte echte Zeile: Hinweis fuer uns
  case "$z" in "@d4a info "*) if [ -n "$GUI" ]; then printf '%s\n' "$z"; else printf '    - %s\n' "${z#@d4a info }"; fi ;;
               "@d4a "*) [ -z "$GUI" ] || printf '%s\n' "$z" ;; *) printf '%s\n' "$z" ;; esac; done
if [ "${PIPESTATUS[0]}" != 0 ]; then
  mark "detail $(tr -d '\033' < "$W/letzte" 2>/dev/null | sed 's/\[[0-9;]*m//g' | cut -c1-200)"
  mark "fehler einrichtung|Das Upgrade konnte nicht abgeschlossen werden."
  say "Das Upgrade konnte nicht abgeschlossen werden."; say "Dein Board läuft weiter wie bisher. Bitte bei darts4all melden."; echo; exit 1
fi
mark "fertig"; say "FERTIG. Dein Board hat jetzt den neuen Stand und holt künftige Updates von selbst."; echo
