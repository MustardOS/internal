#!/usr/bin/env python3
"""Helps the frontend through a network's sign-in page (a captive portal).

    portal.py probe  DIR           find and read the sign-in page
    portal.py submit DIR ANSWERS   send the form with the user's answers (a JSON object of field id to value)

Each command writes DIR/page.json for the frontend:

    {"state": "online" | "portal" | "unsupported" | "error",
     "title": "...", "text": "...", "insecure": false, "message": "...",
     "fields": [{"id": 0, "kind": "text" | "email" | "password" | "check" | "choice", "label": "...",
                 "value": "...", "options": [{"label": "...", "value": "..."}]}]}

The page itself is never run. Sign-in pages that need JavaScript can still be handled by a portal definition, a
small JSON file saying how to recognise the page and what to send (see
https://muos.dev/docs/infrastructure/network-sign-in). Definitions come
from /opt/muos/share/portal and, to try new ones without a new image, MUOS/portal on either SD card. When no
definition matches and the page cannot be filled in, a report for writing one is saved to MUOS/log/portal.

Everything is sent from the device, so the network signs in the device itself (portals recognise devices by their
address).
"""

import fnmatch
import html.parser
import http.cookiejar
import json
import os
import re
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

PROBE_URL = os.environ.get("PORTAL_PROBE_URL", "http://connectivitycheck.gstatic.com/generate_204")
USER_AGENT = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36"
TIMEOUT = 15
TEXT_LIMIT = 4000
REDIRECT_LIMIT = 6

DEVICE_CONFIG = os.environ.get("PORTAL_DEVICE_CONFIG", "/opt/muos/device/config")
SHARED_DEFINITIONS = os.environ.get("PORTAL_DEFINITIONS", "/opt/muos/share/portal")
STEP_LIMIT = 8

VISIBLE_INPUTS = {"text", "email", "tel", "number", "password", "search", "url", ""}
SUBMIT_INPUTS = {"submit", "image", "button"}
ACCEPT_WORDS = re.compile(r"\b(accept|agree|connect|continue|log ?in|sign ?in|get online|start|go online|proceed)\b",
                          re.IGNORECASE)
JS_REDIRECT = re.compile(r"""(?:window\.|document\.|top\.)?location(?:\.href)?\s*(?:=|\.replace\(|\.assign\()\s*["']([^"']+)["']""")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class Session:
    def __init__(self, folder):
        self.jar = http.cookiejar.MozillaCookieJar(os.path.join(folder, "cookies.txt"))
        try:
            self.jar.load(ignore_discard=True, ignore_expires=True)
        except (OSError, http.cookiejar.LoadError):
            pass
        self.insecure = False

    def save(self):
        try:
            self.jar.save(ignore_discard=True, ignore_expires=True)
        except OSError:
            pass

    def open(self, url, data=None, referer=None, follow=True, content_type=None, extra=None):
        """Returns (final url, status, body text). Portals often use certificates a browser would warn about, so a
        failed check is retried without it and the page is marked insecure."""
        headers = {"User-Agent": USER_AGENT, "Accept": "text/html,application/xhtml+xml,*/*;q=0.8"}
        if referer:
            headers["Referer"] = referer
        headers.update(extra or {})
        if data is not None:
            headers["Content-Type"] = content_type or "application/x-www-form-urlencoded"
            data = data.encode("utf-8")

        for verify in (True, False):
            context = ssl.create_default_context() if verify else ssl._create_unverified_context()
            handlers = [urllib.request.HTTPCookieProcessor(self.jar), urllib.request.HTTPSHandler(context=context)]
            if not follow:
                handlers.append(NoRedirect())
            opener = urllib.request.build_opener(*handlers)
            request = urllib.request.Request(url, data=data, headers=headers)
            try:
                with opener.open(request, timeout=TIMEOUT) as response:
                    return response.geturl(), response.status, decode(response), response.headers
            except urllib.error.HTTPError as error:
                return error.geturl() or url, error.code, decode(error) if error.fp else "", error.headers
            except urllib.error.URLError as error:
                if verify and isinstance(error.reason, ssl.SSLError):
                    self.insecure = True
                    continue
                raise
        raise urllib.error.URLError("could not open the page")


def decode(response):
    raw = response.read(512 * 1024)
    charset = response.headers.get_content_charset() or "utf-8"
    return raw.decode(charset, "replace")


def fetch(session, url, data=None, referer=None, content_type=None, extra=None):
    """Opens a page and follows HTTP, meta refresh and simple JavaScript redirects. The page keeps its raw HTML and
    the addresses it went through, for definitions and reports."""
    chain = []
    for _ in range(REDIRECT_LIMIT):
        result = session.open(url, data=data, referer=referer, content_type=content_type, extra=extra)
        final, status, body = result[0], result[1], result[2]
        chain += [url] if url == final else [url, final]
        page = PageParser(final)
        page.feed(body)
        page.html, page.chain = body, chain
        target = page.refresh or (JS_REDIRECT.search(body).group(1) if not page.forms and JS_REDIRECT.search(body) else "")
        if not target:
            return final, status, page
        referer, url, data, content_type = final, urllib.parse.urljoin(final, target), None, None
    return final, status, page


def online(session):
    """True when the connectivity check gets its empty 204 answer, so the network lets the device through."""
    try:
        result = session.open(PROBE_URL, follow=False)
    except (urllib.error.URLError, OSError, ValueError):
        return False, ""
    status = result[1]
    if status == 204:
        return True, ""
    location = result[3].get("Location", "") if result[3] else ""
    return False, location or (result[0] if status == 200 else "")


class PageParser(html.parser.HTMLParser):
    """Collects the page title, its readable text, its forms and links that look like an accept button."""

    def __init__(self, base):
        super().__init__(convert_charrefs=True)
        self.base = base
        self.title = ""
        self.text = []
        self.forms = []
        self.links = []
        self.labels = {}
        self.refresh = ""
        self.skip = 0
        self.in_title = False
        self.form = None
        self.select = None
        self.option = None
        self.label_for = None
        self.label_text = []
        self.link = None
        self.recent = []
        self.scripts = []
        self.html = ""
        self.chain = []

    def handle_starttag(self, tag, attrs):
        a = {k: (v or "") for k, v in attrs}
        if tag in ("script", "style", "noscript", "template"):
            self.skip += 1
            if tag == "script" and a.get("src"):
                self.scripts.append(urllib.parse.urljoin(self.base, a["src"]))
        elif tag == "title":
            self.in_title = True
        elif tag == "meta" and a.get("http-equiv", "").lower() == "refresh":
            match = re.search(r"url\s*=\s*['\"]?([^'\";]+)", a.get("content", ""), re.IGNORECASE)
            if match:
                self.refresh = match.group(1).strip()
        elif tag == "form":
            self.form = {"action": urllib.parse.urljoin(self.base, a.get("action", "") or self.base),
                         "method": a.get("method", "get").lower(), "inputs": [], "submits": []}
            self.forms.append(self.form)
        elif tag == "label":
            self.label_for = a.get("for", "")
            self.label_text = []
            self.label_start = len(self.form["inputs"]) if self.form is not None else None
        elif tag == "a" and a.get("href") and not a["href"].startswith(("#", "javascript:", "mailto:", "tel:")):
            self.link = {"href": urllib.parse.urljoin(self.base, a["href"]), "text": []}
        elif self.form is not None:
            self.form_tag(tag, a)

    def form_tag(self, tag, a):
        name = a.get("name", "")
        kind = a.get("type", "text" if tag == "input" else tag).lower()
        # An explicit label wins, then the field's name ("room_number" becomes "Room number"), then nearby text
        nearby = " ".join(name.replace("_", " ").replace("-", " ").split()).capitalize() if name else \
            (self.recent[-1] if self.recent else "")
        label = a.get("aria-label") or a.get("placeholder") or a.get("title") or ""
        if tag == "input":
            if kind in SUBMIT_INPUTS:
                self.form["submits"].append({"name": name, "value": a.get("value", ""), "text": a.get("value", "")})
            elif kind == "hidden":
                self.form["inputs"].append({"kind": "hidden", "name": name, "value": a.get("value", "")})
            elif kind in ("checkbox", "radio"):
                self.form["inputs"].append({"kind": kind, "name": name, "value": a.get("value", "on"),
                                            "id": a.get("id", ""), "label": label or nearby,
                                            "checked": "checked" in a, "required": "required" in a})
            elif kind in VISIBLE_INPUTS or kind not in ("file", "reset"):
                self.form["inputs"].append({"kind": "password" if kind == "password" else "email" if kind == "email"
                                            else "text", "name": name, "value": a.get("value", ""),
                                            "id": a.get("id", ""), "label": label or nearby})
        elif tag == "textarea":
            self.form["inputs"].append({"kind": "text", "name": name, "value": "", "id": a.get("id", ""),
                                        "label": label or nearby})
        elif tag == "select":
            self.select = {"kind": "choice", "name": name, "id": a.get("id", ""), "label": label or nearby,
                           "options": [], "value": ""}
            self.form["inputs"].append(self.select)
        elif tag == "option" and self.select is not None:
            self.option = {"value": a.get("value"), "label": "", "selected": "selected" in a}
            self.select["options"].append(self.option)
        elif tag == "button" and a.get("type", "submit").lower() == "submit":
            self.form["submits"].append({"name": name, "value": a.get("value", ""), "text": ""})

    def handle_endtag(self, tag):
        if tag in ("script", "style", "noscript", "template"):
            self.skip = max(0, self.skip - 1)
        elif tag == "title":
            self.in_title = False
        elif tag == "form":
            self.form = None
        elif tag == "select":
            if self.select and self.select["options"]:
                chosen = next((o for o in self.select["options"] if o["selected"]), self.select["options"][0])
                self.select["value"] = chosen["value"] if chosen["value"] is not None else chosen["label"]
            self.select = None
        elif tag == "option":
            self.option = None
        elif tag == "label":
            text = " ".join(self.label_text).strip()
            if self.label_for and text:
                self.labels[self.label_for] = text
            elif text and self.form is not None and getattr(self, "label_start", None) is not None:
                # <label><input type="checkbox"> I agree</label>: the text belongs to the inputs it wraps
                for item in self.form["inputs"][self.label_start:]:
                    item["label"] = text
            self.label_for = None
            self.label_start = None
        elif tag == "a" and self.link:
            self.link["text"] = " ".join(self.link["text"]).strip()
            self.links.append(self.link)
            self.link = None

    def handle_data(self, data):
        if self.skip:
            return
        text = " ".join(data.split())
        if not text:
            return
        if self.in_title:
            self.title += text
            return
        if self.option is not None:
            self.option["label"] += text
            return
        if self.label_for is not None:
            self.label_text.append(text)
        if self.link is not None:
            self.link["text"].append(text)
        if self.form is not None and self.form["submits"] and not self.form["submits"][-1]["text"]:
            self.form["submits"][-1]["text"] = text
        self.recent.append(text)
        self.text.append(text)


def main_form(page):
    """The form most likely to be the sign-in one: it can be submitted and asks for the most."""
    usable = [f for f in page.forms if f["submits"] or any(i["kind"] != "hidden" for i in f["inputs"])]
    if not usable:
        return None
    return max(usable, key=lambda f: (bool(f["submits"]), sum(i["kind"] != "hidden" for i in f["inputs"])))


def describe(page, form, session):
    """Turns the form into the fields the frontend shows, and keeps what is needed to send it."""
    fields, spec = [], []
    radios = {}
    for item in form["inputs"] if form else []:
        if item["kind"] == "hidden":
            continue
        label = page.labels.get(item.get("id", ""), "") or item.get("label", "") or item.get("name", "")
        label = label[:80]
        if item["kind"] == "radio":
            group = radios.get(item["name"])
            if group is None:
                group = {"kind": "choice", "name": item["name"], "label": item["name"], "options": [], "value": ""}
                radios[item["name"]] = group
                spec.append(group)
            group["options"].append({"label": label or item["value"], "value": item["value"]})
            if item["checked"] or not group["value"]:
                group["value"] = item["value"]
            continue
        entry = dict(item, label=label)
        if entry["kind"] == "choice":
            entry["options"] = [{"label": (o["label"] or o["value"] or "")[:60],
                                 "value": o["value"] if o["value"] is not None else o["label"]} for o in item["options"]]
        spec.append(entry)

    for number, entry in enumerate(spec):
        field = {"id": number, "kind": entry["kind"], "label": entry["label"] or entry.get("name", ""),
                 "value": "1" if entry["kind"] == "checkbox" and entry.get("checked") else entry.get("value", "")}
        if entry["kind"] == "checkbox":
            field["kind"] = "check"
            field["value"] = "1" if entry.get("checked") else "0"
        if entry["kind"] == "choice":
            field["options"] = entry["options"]
        fields.append(field)
    return fields, spec


def write(folder, result):
    path = os.path.join(folder, "page.json")
    with open(path + ".tmp", "w", encoding="utf-8") as handle:
        json.dump(result, handle, ensure_ascii=False)
    os.replace(path + ".tmp", path)


def read_page(session, url, folder, referer=None, data=None):
    final, status, page = fetch(session, url, data=data, referer=referer)
    text = " ".join(page.text)[:TEXT_LIMIT]
    form = main_form(page)
    result = {"state": "portal", "title": page.title[:80], "text": text, "insecure": session.insecure,
              "message": "", "fields": []}

    definition = find_definition(final, url, page)
    if definition:
        result["title"] = definition.get("name", "")[:80] or result["title"]
        result["fields"] = definition_fields(definition)
        saved = {"type": "definition", "file": definition["_file"], "url": final,
                 "context": base_context(final, url, page)}
        saved["context"].update(extract(definition.get("extract"), page.html + "\n" + final))
        with open(os.path.join(folder, "form.json"), "w", encoding="utf-8") as handle:
            json.dump(saved, handle)
        write(folder, result)
        return

    if form:
        fields, spec = describe(page, form, session)
        result["fields"] = fields
        saved = {"type": "form", "url": final, "action": form["action"], "method": form["method"],
                 "hidden": [i for i in form["inputs"] if i["kind"] == "hidden" and i["name"]],
                 "fields": spec, "submit": form["submits"][0] if form["submits"] else None}
    else:
        accept = next((l for l in page.links if ACCEPT_WORDS.search(l["text"])), None)
        if not accept:
            result["state"] = "unsupported"
            result["report"] = write_report(page, "no form or accept link, the page probably needs JavaScript")
            write(folder, result)
            return
        saved = {"type": "link", "url": final, "href": accept["href"]}

    with open(os.path.join(folder, "form.json"), "w", encoding="utf-8") as handle:
        json.dump(saved, handle)
    write(folder, result)


def probe(folder):
    session = Session(folder)
    try:
        is_online, location = online(session)
        if is_online:
            write(folder, {"state": "online", "fields": []})
            return
        if not location:
            write(folder, {"state": "error", "message": "no sign-in page", "fields": []})
            return
        read_page(session, urllib.parse.urljoin(PROBE_URL, location), folder)
    except (urllib.error.URLError, OSError, ValueError) as error:
        write(folder, {"state": "error", "message": str(getattr(error, "reason", error))[:120], "fields": []})
    finally:
        session.save()


def submit(folder, answers_path):
    session = Session(folder)
    try:
        with open(os.path.join(folder, "form.json"), encoding="utf-8") as handle:
            saved = json.load(handle)
        with open(answers_path, encoding="utf-8") as handle:
            answers = json.load(handle)

        if saved["type"] == "definition":
            definition = load_definition(saved["file"])
            context = dict(saved["context"])
            context.update(answer_context(definition, answers))
            page = run_steps(session, definition, context, saved["url"])
        elif saved["type"] == "link":
            fetch(session, saved["href"], referer=saved["url"])
        else:
            pairs = [(i["name"], i["value"]) for i in saved["hidden"]]
            for number, entry in enumerate(saved["fields"]):
                value = str(answers.get(str(number), entry.get("value", "")))
                if not entry.get("name"):
                    continue
                if entry["kind"] == "checkbox":
                    if value == "1":
                        pairs.append((entry["name"], entry.get("value") or "on"))
                else:
                    pairs.append((entry["name"], value))
            if saved.get("submit") and saved["submit"].get("name"):
                pairs.append((saved["submit"]["name"], saved["submit"].get("value", "")))
            body = urllib.parse.urlencode(pairs)
            if saved["method"] == "post":
                final, _, page = fetch(session, saved["action"], data=body, referer=saved["url"])
            else:
                joiner = "&" if "?" in saved["action"] else "?"
                final, _, page = fetch(session, saved["action"] + (joiner + body if body else ""), referer=saved["url"])

        is_online, location = online(session)
        if is_online:
            write(folder, {"state": "online", "fields": []})
        elif saved["type"] == "definition":
            # A definition that no longer signs in, as the portal changed: report what it got for whoever fixes it
            report = write_report(page, "the definition %s ran but the device is still not online"
                                  % os.path.basename(saved["file"])) if page else ""
            write(folder, {"state": "error", "message": "still not online", "report": report, "fields": []})
        elif location:
            # Another step, such as a second page of terms or a confirmation
            read_page(session, urllib.parse.urljoin(PROBE_URL, location), folder)
        else:
            write(folder, {"state": "error", "message": "still not online", "fields": []})
    except (urllib.error.URLError, OSError, ValueError, KeyError) as error:
        write(folder, {"state": "error", "message": str(getattr(error, "reason", error))[:120], "fields": []})
    finally:
        session.save()


# Portal definitions


def device_value(name):
    try:
        with open(os.path.join(DEVICE_CONFIG, name), encoding="utf-8") as handle:
            return handle.readline().strip()
    except OSError:
        return ""


def device_interface():
    active = device_value("network/iface_active")
    return active if active and os.path.isdir("/sys/class/net/" + active) else device_value("network/iface")


def device_mac():
    try:
        with open("/sys/class/net/%s/address" % device_interface(), encoding="utf-8") as handle:
            return handle.read().strip().lower()
    except OSError:
        return ""


def device_ip():
    try:
        out = subprocess.run(["ip", "-4", "-o", "addr", "show", "dev", device_interface()], capture_output=True,
                             text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return ""
    match = re.search(r"inet (\d+\.\d+\.\d+\.\d+)", out)
    return match.group(1) if match else ""


def storage_folders(*parts):
    """MUOS/... on each mounted SD card, the first card first."""
    folders = []
    for card in ("rom", "sdcard"):
        mount = device_value("storage/%s/mount" % card)
        if mount and os.path.isdir(os.path.join(mount, "MUOS")):
            folders.append(os.path.join(mount, "MUOS", *parts))
    return folders


def load_definition(path):
    with open(path, encoding="utf-8") as handle:
        definition = json.load(handle)
    definition["_file"] = path
    return definition


def definitions():
    """Definitions on the SD cards first, so a user's copy replaces a shipped one with the same file name."""
    found, seen = [], set()
    for folder in storage_folders("portal") + [SHARED_DEFINITIONS]:
        try:
            names = sorted(n for n in os.listdir(folder) if n.endswith(".json"))
        except OSError:
            continue
        for name in names:
            if name in seen:
                continue
            seen.add(name)
            try:
                found.append(load_definition(os.path.join(folder, name)))
            except (OSError, ValueError):
                continue
    return found


def as_list(value):
    return value if isinstance(value, list) else [value]


def find_definition(final, redirect, page):
    """The first definition whose match rules all hold: host (wildcards allowed), url and text (regular
    expressions, ignoring case, against the addresses and the raw page)."""
    urls = [u for u in [redirect, final] + page.chain if u]
    hosts = {urllib.parse.urlparse(u).hostname or "" for u in urls}
    for definition in definitions():
        rules = definition.get("match") or {}
        if not rules:
            continue
        try:
            if "host" in rules and not any(fnmatch.fnmatch(h, p.lower()) for h in hosts for p in as_list(rules["host"])):
                continue
            if "url" in rules and not any(re.search(rules["url"], u, re.IGNORECASE) for u in urls):
                continue
            if "text" in rules and not re.search(rules["text"], page.html, re.IGNORECASE):
                continue
        except re.error:
            continue
        return definition
    return None


def base_context(final, redirect, page):
    """Values every definition can use: {portal_url}, {redirect_url}, {host}, {mac}, {ip}, {query.NAME} from the
    sign-in page's addresses and {form.NAME} from the fields on the page."""
    context = {"portal_url": final, "redirect_url": redirect, "host": urllib.parse.urlparse(final).hostname or "",
               "mac": device_mac(), "ip": device_ip()}
    context["mac_dash"] = context["mac"].replace(":", "-")
    context["mac_bare"] = context["mac"].replace(":", "")
    for url in [redirect, final] + page.chain:
        for key, value in urllib.parse.parse_qsl(urllib.parse.urlparse(url or "").query):
            context.setdefault("query." + key, value)
    for form in page.forms:
        for item in form["inputs"]:
            if item.get("name"):
                context.setdefault("form." + item["name"], item.get("value", ""))
    return context


def extract(rules, text):
    """Named values captured with regular expressions, the first group (or the whole match)."""
    values = {}
    for name, pattern in (rules or {}).items():
        try:
            match = re.search(pattern, text, re.IGNORECASE | re.DOTALL)
        except re.error:
            continue
        if match:
            values[name] = match.group(1) if match.groups() else match.group(0)
    return values


def definition_fields(definition):
    fields = []
    for number, ask in enumerate(definition.get("ask") or []):
        kind = ask.get("kind", "text")
        field = {"id": number, "kind": kind if kind in ("text", "email", "password", "check", "choice") else "text",
                 "label": ask.get("label") or ask.get("name", ""), "value": ask.get("value", "")}
        if field["kind"] == "check":
            field["value"] = "1" if ask.get("checked") else "0"
        if field["kind"] == "choice":
            field["options"] = [{"label": o.get("label", o.get("value", "")), "value": o.get("value", "")}
                                for o in ask.get("options", [])]
            field["value"] = field["value"] or (field["options"][0]["value"] if field["options"] else "")
        fields.append(field)
    return fields


def answer_context(definition, answers):
    """The user's answers by the names the definition gave them. A tick becomes its on or off value."""
    values = {}
    for number, ask in enumerate(definition.get("ask") or []):
        if not ask.get("name"):
            continue
        value = str(answers.get(str(number), ask.get("value", "")))
        if ask.get("kind") == "check":
            value = ask.get("on", "1") if value == "1" else ask.get("off", "0")
        values[ask["name"]] = value
    return values


PLACEHOLDER = re.compile(r"\{([A-Za-z0-9_.:-]+)\}")


def fill(value, context):
    """Puts {name} values into strings, lists and objects; an unknown name becomes empty."""
    if isinstance(value, str):
        return PLACEHOLDER.sub(lambda m: str(context.get(m.group(1), "")), value)
    if isinstance(value, list):
        return [fill(v, context) for v in value]
    if isinstance(value, dict):
        return {k: fill(v, context) for k, v in value.items()}
    return value


def run_steps(session, definition, context, referer):
    """Sends a definition's requests in order. Each step can capture values for the ones after it."""
    page = None
    for step in (definition.get("steps") or [])[:STEP_LIMIT]:
        url = fill(step.get("url", ""), context)
        if not url.startswith(("http://", "https://")):
            raise ValueError("a definition step needs an http or https url")
        method = step.get("method", "GET").upper()
        headers = {str(k): str(v) for k, v in fill(step.get("headers") or {}, context).items()}
        body, content_type = None, None
        if "json" in step:
            body, content_type = json.dumps(fill(step["json"], context)), "application/json"
        elif "form" in step:
            encoded = urllib.parse.urlencode(fill(step["form"], context))
            if method == "GET":
                url += ("&" if "?" in url else "?") + encoded
            else:
                body = encoded
        if method == "POST" and body is None:
            body = ""
        final, _, page = fetch(session, url, data=body, referer=referer, content_type=content_type, extra=headers)
        context.update(extract(step.get("extract"), page.html + "\n" + final))
        referer = final
        time.sleep(min(float(step.get("wait", 0) or 0), 10))
    return page


# Reports


def mask_device(text):
    """Takes the device's own MAC address and IP out of a report before it is shared."""
    mac = device_mac()
    if mac:
        bare = mac.replace(":", "")
        for form in {mac, mac.replace(":", "-"), mac.replace(":", "%3A"), bare}:
            text = re.sub(re.escape(form), "[device-mac]", text, flags=re.IGNORECASE)
    ip = device_ip()
    if ip:
        text = re.sub(r"(?<![\d.])" + re.escape(ip) + r"(?![\d.])", "[device-ip]", text)
    return text


def write_report(page, reason):
    """Saves what is needed to write a definition for this portal to MUOS/log/portal on an SD card, returning
    where it went (or an empty string)."""
    folders = storage_folders("log", "portal")
    if not folders or page is None:
        return ""
    host = urllib.parse.urlparse(page.base).hostname or "portal"
    stem = "%s_%s" % (re.sub(r"[^A-Za-z0-9.-]", "_", host), time.strftime("%Y%m%d_%H%M%S"))
    name, number = stem + ".txt", 1
    while os.path.exists(os.path.join(folders[0], name)):
        number += 1
        name = "%s_%d.txt" % (stem, number)
    lines = ["MustardOS sign-in page report", "Why: " + reason, "Saved: " + time.strftime("%Y-%m-%d %H:%M:%S"),
             "", "Addresses, in order:"] + ["  " + u for u in page.chain]
    lines += ["", "Title: " + page.title, "", "Forms:"]
    for form in page.forms:
        lines.append("  %s %s" % (form["method"].upper(), form["action"]))
        lines += ["    %s %s = %s" % (i["kind"], i.get("name", ""), i.get("value", "")) for i in form["inputs"]]
    lines += ["", "Scripts:"] + ["  " + u for u in page.scripts]
    lines += ["", "Page:", page.html]
    try:
        os.makedirs(folders[0], exist_ok=True)
        with open(os.path.join(folders[0], name), "w", encoding="utf-8") as handle:
            handle.write(mask_device("\n".join(lines)))
    except OSError:
        return ""
    return "MUOS/log/portal/" + name


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ("probe", "submit") or (sys.argv[1] == "submit" and len(sys.argv) < 4):
        sys.exit(__doc__)
    folder = sys.argv[2]
    os.makedirs(folder, exist_ok=True)
    if sys.argv[1] == "probe":
        for name in ("cookies.txt", "form.json"):
            try:
                os.remove(os.path.join(folder, name))
            except OSError:
                pass
        probe(folder)
    else:
        submit(folder, sys.argv[3])


if __name__ == "__main__":
    main()
