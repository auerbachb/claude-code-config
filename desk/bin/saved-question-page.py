#!/usr/bin/env python3
"""Foreground, loopback-only Desk page for the operator's saved questions."""

import argparse
import fcntl
import hashlib
import html
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import signal
import subprocess
import sys
import tempfile
import threading
from urllib.parse import parse_qs


BIN = Path(__file__).resolve().parent
UNATTENDED = BIN.parents[1] / ".claude" / "scripts" / "unattended.sh"
FIELDS = (("now", "Now"), ("change", "Change"), ("why", "Why"), ("risk", "Risk"),
          ("context", "Background"), ("did", "Meanwhile"), ("links", "Links"))
MAX_BODY = 64 * 1024
STYLE = """
:root{color-scheme:light dark;font:17px/1.5 system-ui,sans-serif}
body{max-width:48rem;margin:2rem auto;padding:0 1rem}
article{border-top:1px solid GrayText;padding:1rem 0}h2{margin:.25rem 0}
dt{font-weight:600}dd{margin:0 0 .5rem}dd,h2,label{white-space:pre-wrap;overflow-wrap:anywhere}
fieldset{margin:1rem 0}label{display:block;padding:.25rem}textarea{box-sizing:border-box;width:100%}
button{font:inherit;margin:.3rem .5rem .3rem 0;padding:.3rem .7rem}
"""
# Hide immediately on tab suspension; a resumed or restored tab must revalidate
# before exposing old controls. Server-side POST validation remains authoritative.
WATCH = """
const area = document.getElementById('questions');
let epoch = 0;
async function check() {
  const current = ++epoch;
  if (document.hidden) { area.hidden = true; return; }
  try {
    const response = await fetch('./', {cache:'no-store'});
    if (!response.ok) throw Error();
    const fresh = new DOMParser().parseFromString(await response.text(), 'text/html')
                                 .getElementById('questions');
    if (!fresh || current !== epoch || document.hidden) return;
    const sameVisit = fresh.dataset.generation === area.dataset.generation;
    const previous = new Map(Array.from(area.querySelectorAll('article'), card => [card.dataset.question, card]));
    const desired = Array.from(fresh.children, card => {
      const existing = sameVisit && previous.get(card.dataset.question);
      if (!existing) return card;
      // unattended.sh update changes the brief while the operator may be typing below it.
      const updatedBrief = card.querySelector('dl');
      const currentBrief = existing.querySelector('dl');
      if (!currentBrief.isEqualNode(updatedBrief)) currentBrief.replaceWith(updatedBrief);
      return existing;
    });
    // Only remove stale or moved cards. A surviving form keeps focus, typed text and selection.
    const retained = new Set(desired);
    for (const child of [...area.children]) if (!retained.has(child)) child.remove();
    desired.forEach((card, index) => {
      if (area.children[index] !== card) area.insertBefore(card, area.children[index] || null);
    });
    area.dataset.generation = fresh.dataset.generation;
    area.hidden = false;
  } catch (_) {
    if (current === epoch) area.hidden = true;
  }
}
area.addEventListener('submit', async event => {
  event.preventDefault();
  const form = event.target;
  const status = form.querySelector('[role="alert"]');
  const values = new URLSearchParams(new FormData(form));
  values.set('action', event.submitter ? event.submitter.value : 'answer');
  const buttons = [...form.querySelectorAll('button')];
  if (buttons.some(button => button.disabled)) return;
  buttons.forEach(button => { button.disabled = true; });
  status.textContent = '';
  try {
    const response = await fetch(form.getAttribute('action'), {
      method:'POST', body:values, headers:{Accept:'application/json'}
    });
    if (!response.ok) throw Error(await response.text());
    await check();
  } catch (error) {
    status.textContent = error.message || 'The answer could not be recorded.';
  } finally {
    buttons.forEach(button => { button.disabled = false; });
  }
});
function resume() { area.hidden = true; check(); }
document.addEventListener('visibilitychange', resume);
window.addEventListener('pageshow', resume);
window.addEventListener('focus', resume);
window.addEventListener('pagehide', () => { ++epoch; area.hidden = true; });
setInterval(check, 15000);
check();
"""


class PageError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def write_private_json(path, value):
    fd, name = tempfile.mkstemp(dir=path.parent, prefix="." + path.name + "-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            json.dump(value, out)
        os.replace(name, path)
    finally:
        Path(name).unlink(missing_ok=True)


def command(argv):
    try:
        return subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, timeout=10, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise PageError(503, "The saved question service is unavailable.") from exc


def generation():
    result = command([sys.executable, str(BIN / "saved-question-offer.py"), "gate"])
    if result.returncode:
        return ""
    token = result.stdout.decode("utf-8").strip()
    if not token or len(token) > 512:
        raise PageError(503, "The return could not be verified.")
    return token


def questions():
    result = command([str(UNATTENDED), "list", "--all", "--json", "--for-delivery"])
    if result.returncode:
        raise PageError(503, "Saved questions could not be read.")
    try:
        rows = json.loads(result.stdout)
        if not isinstance(rows, list):
            raise ValueError()
        opened = {}
        for row in rows:
            if row["status"] != "open":
                continue
            key = (row["repo"], row["id"])
            if not isinstance(key[0], str) or not key[0] or not re.fullmatch(r"U-[0-9]+", key[1]):
                raise ValueError()
            if key in opened:
                raise ValueError()
            opened[key] = row
        return opened
    except (KeyError, TypeError, ValueError) as exc:
        raise PageError(503, "Saved questions could not be read.") from exc


def answer(repo, item, text):
    result = command([str(UNATTENDED), "answer", item, "--repo", repo, "--by", "operator", "--answer", text])
    if result.returncode:
        raise PageError(409, "The answer was refused. Reload the page to see the current question.")


def unmarked(label):
    return re.sub(r"\s*\(recommended\)\s*$", "", label, flags=re.IGNORECASE) or label


def options(row):
    labels = row.get("options") or []
    if not isinstance(labels, list):
        raise PageError(503, "The saved options could not be read.")
    rec = row.get("recommended")
    labels = list(dict.fromkeys(v for v in labels if isinstance(v, str) and v.strip()))
    if not isinstance(rec, str) or not rec.strip():
        return labels
    matches = [label for label in labels if unmarked(label) == unmarked(rec)]
    first = rec if rec in labels or not matches else matches[0]
    return [first] + [label for label in labels if label not in matches]


def choice_id(label):
    return hashlib.sha256(label.encode()).hexdigest()


def hidden(name, value):
    return '<input type="hidden" name="%s" value="%s">' % (name, html.escape(value, quote=True))


def menu(row, gen, csrf):
    rec = row.get("recommended")
    details = []
    for key, title in FIELDS:
        value = row.get(key)
        if not value and key in ("context", "links"):
            continue
        details.append("<dt>%s</dt><dd>%s</dd>" % (title, html.escape(value or "Not recorded (recording defect).")))
    choices = []
    for index, label in enumerate(options(row)):
        tagged = index == 0 and isinstance(rec, str) and rec.strip()
        tag = " <strong>(recommended)</strong>" if tagged else ""
        choices.append('<label><input required type="radio" name="choice" value="%s"> %s%s</label>' %
                       (choice_id(label), html.escape(unmarked(label) if tagged else label), tag))
    return "".join([
        '<article data-question="' + choice_id(json.dumps([row["repo"], row["id"]])) + '"><small>',
        html.escape(row["repo"]), " · ", html.escape(row["id"]), "</small><h2>",
        html.escape(row.get("question") or "Question not recorded (recording defect)."), "</h2><dl>",
        "".join(details), '</dl><form method="post" action="act">', hidden("csrf", csrf),
        hidden("generation", gen), hidden("repo", row["repo"]), hidden("id", row["id"]),
        '<fieldset><legend>Choose an answer</legend>', "".join(choices),
        '<label><input required type="radio" name="choice" value="other"> Other</label>',
        '<label>Your answer<textarea name="other" maxlength="4000"></textarea></label></fieldset>',
        '<button name="action" value="answer">Save answer</button>',
        '<button name="action" value="dismiss" formnovalidate>Dismiss for this return</button><p role="alert"></p></form></article>'])


class Page(ThreadingHTTPServer):
    def __init__(self, directory, gate=generation, listing=questions, record=answer):
        self.directory, self.gate, self.listing, self.record = directory, gate, listing, record
        self.capability = secrets.token_urlsafe(32)
        self.csrf = secrets.token_urlsafe(32)
        self.lock = threading.Lock()
        super().__init__(("127.0.0.1", 0), Handler)
        self.host = "127.0.0.1:%d" % self.server_port
        self.origin = "http://" + self.host
        self.prefix = "/" + self.capability + "/"

    def dismissed(self, gen):
        try:
            info = json.loads((self.directory / "menu-dismissals.json").read_text(encoding="utf-8"))
            if info["generation"] == gen:
                return {tuple(key) for key in info["questions"]}
        except FileNotFoundError:
            pass
        except (OSError, ValueError, TypeError, KeyError) as exc:
            raise PageError(503, "Dismissed questions could not be read.") from exc
        return set()

    def view(self):
        with self.lock:
            gen = self.gate()
            content = "<p>Saved questions are available during an attended daytime return.</p>"
            if gen:
                dismissed = self.dismissed(gen)
                rows = self.listing()
                if self.gate() != gen:
                    raise PageError(409, "The return changed. Reload to continue.")
                content = "".join(menu(row, gen, self.csrf) for key, row in rows.items() if key not in dismissed)
                content = content or "<p>No saved questions to show for this return.</p>"
        return ('<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" '
                'content="width=device-width, initial-scale=1"><title>Saved questions · Desk</title><style>' +
                STYLE + '</style><h1>Saved questions</h1><noscript>Enable JavaScript to see the current return.</noscript>'
                '<main id="questions" hidden data-generation="' + html.escape(gen, quote=True) + '">' +
                content + '</main><script src="watch.js"></script></html>')

    def act(self, form):
        if not secrets.compare_digest(form.get("csrf", "").encode(), self.csrf.encode()):
            raise PageError(403, "The form could not be verified.")
        action = form.get("action")
        if action not in ("answer", "dismiss"):
            raise PageError(400, "Choose an action.")
        key = form.get("repo", ""), form.get("id", "")
        with self.lock:
            gen = self.gate()
            if not gen or gen != form.get("generation"):
                raise PageError(409, "This return is no longer active.")
            row = self.listing().get(key)
            dismissed = self.dismissed(gen)
            if not row or key in dismissed:
                raise PageError(409, "This question is no longer open on the page.")
            if self.gate() != gen:
                raise PageError(409, "This return is no longer active.")
            if action == "dismiss":
                dismissed.add(key)
                write_private_json(self.directory / "menu-dismissals.json",
                                   {"generation": gen, "questions": sorted(dismissed)})
                return
            choice = form.get("choice", "")
            if choice == "other":
                text = form.get("other", "").replace("\r\n", "\n").replace("\r", "\n")
                if not text.strip() or len(text) > 4000 or "\x00" in text:
                    raise PageError(400, "Enter an answer of up to 4,000 characters.")
            else:
                labels = {choice_id(v): v for v in options(row)}
                if choice not in labels:
                    raise PageError(409, "Choose one of the current saved options.")
                text = labels[choice]
            self.record(*key, text)


class Handler(BaseHTTPRequestHandler):
    timeout = 5

    def log_message(self, *args):
        pass  # Built-in access logs include capability paths.

    def send_content(self, status, kind, value, **headers):
        body = value.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", kind + "; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        for key, val in headers.items():
            self.send_header(key, val)
        self.send_header("Cache-Control", "no-store")
        # Browsers need a same-origin referrer policy to send Origin on native form POST.
        self.send_header("Referrer-Policy", "same-origin")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; "
                         "connect-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(body)

    def route(self, post=False):
        srv = self.server
        if self.headers.get_all("Host") != [srv.host] or not self.path.startswith(srv.prefix):
            raise PageError(404, "Page unavailable.")
        route = self.path[len(srv.prefix):]
        if not post:
            if route == "health":
                return self.send_content(200, "text/plain", "saved-question-page-v1")
            if route == "watch.js":
                return self.send_content(200, "text/javascript", WATCH)
            if route == "":
                return self.send_content(200, "text/html", srv.view())
        elif route == "act":
            if self.headers.get_all("Origin") != [srv.origin]:
                raise PageError(403, "The origin could not be verified.")
            if self.headers.get_content_type() != "application/x-www-form-urlencoded":
                raise PageError(415, "Unsupported form encoding.")
            sizes = self.headers.get_all("Content-Length") or []
            if self.headers.get("Transfer-Encoding") or len(sizes) != 1 or not re.fullmatch("[0-9]{1,6}", sizes[0]):
                raise PageError(400, "Invalid request length.")
            size = int(sizes[0])
            if size > MAX_BODY:
                raise PageError(413, "Form is too large.")
            data = self.rfile.read(size)
            if len(data) != size:
                raise PageError(400, "Incomplete form.")
            try:
                values = parse_qs(data.decode("ascii"), keep_blank_values=True, strict_parsing=True,
                                  max_num_fields=8, errors="strict")
                if any(len(v) != 1 for v in values.values()):
                    raise ValueError()
            except (UnicodeError, ValueError) as exc:
                raise PageError(400, "Invalid form.") from exc
            srv.act({k: v[0] for k, v in values.items()})
            if self.headers.get("Accept") == "application/json":
                return self.send_content(204, "application/json", "")
            return self.send_content(303, "text/plain", "", Location=srv.prefix)
        raise PageError(404, "Page unavailable.")

    def dispatch(self, post):
        try:
            self.route(post)
        except PageError as exc:
            self.send_content(exc.status, "text/plain", str(exc))
        except (OSError, TypeError, ValueError):
            self.send_content(503, "text/plain", "The saved question service is unavailable.")

    def do_GET(self):
        self.dispatch(False)

    def do_POST(self):
        self.dispatch(True)


def main():
    argparse.ArgumentParser(description=__doc__).parse_args()
    directory = Path(os.environ.get("UNATTENDED_DIR") or Path.home() / ".claude" / "unattended")
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    endpoint = directory / "menu-page.json"
    with os.fdopen(os.open(directory / "menu-page.lock", os.O_RDWR | os.O_CREAT, 0o600), "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("The saved question page is already running.", file=sys.stderr)
            return 1
        with Page(directory) as server:
            write_private_json(endpoint, {"url": server.origin + server.prefix})
            print("Desk saved question page is running. Press Ctrl-C to stop.", flush=True)
            try:
                server.serve_forever()
            except KeyboardInterrupt:
                pass
            finally:
                endpoint.unlink(missing_ok=True)
    return 0


if __name__ == "__main__":
    def stop(signum, frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, stop)
    sys.exit(main())
