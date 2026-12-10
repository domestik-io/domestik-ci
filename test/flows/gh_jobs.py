#!/usr/bin/env python3
"""Jobs et étapes actifs d'un workflow GitHub pour un événement donné (golden des flows).

    gh_jobs.py WORKFLOW.json CONTEXTE.json

WORKFLOW.json : le workflow converti en JSON (yq -o=json). CONTEXTE.json : {"github": {...},
"inputs": {...}}, les valeurs lues par les conditions. Évalue les `if:` des jobs et des étapes
comme GitHub Actions, pour le sous-ensemble d'expressions utilisé par les flows : chemins de
contexte, chaînes, == et != (insensibles à la casse), &&, ||, !, parenthèses, startsWith(),
contains(), format(), success(), always(), failure(), cancelled(). Un job dont un `needs` est
sauté est sauté, sauf si sa condition appelle une fonction de statut (always()…), comme sur GitHub.
Le success() implicite porte sur toute la chaîne des needs, pas seulement sur les needs directs : un
job sauté en amont (lint hors PR) saute aussi les jobs en aval qui n'ont pas de garde explicite
(`!cancelled() && !failure() && (…)`), même si leurs needs directs ont réussi.
Contexte needs : needs.<job>.result (success si le job est actif, skipped sinon) et
needs.<job>.outputs, lus dans CONTEXTE.json sous "job_outputs" ; steps.<id>.outputs est lu sous
"steps" (sorties de scripts que ce simulateur ne lance pas).

Sortie, une ligne par job actif, dans l'ordre du fichier :
    job [environment X] [needs a,b] : étape, étape
où une étape est nommée par son id, ou par le nom de l'action domestik qu'elle utilise.
Une expression hors de ce sous-ensemble est une erreur (code 2) : le golden ne ment pas.
"""
import json
import re
import sys

TOKEN = re.compile(
    r"\s*(?:(?P<str>'(?:[^']|'')*')|(?P<op>==|!=|&&|\|\||!|\(|\)|,)"
    r"|(?P<id>[A-Za-z_][A-Za-z0-9_.\-]*)|(?P<num>\d+))"
)
STATUS = {"success", "always", "failure", "cancelled"}


class Parser:
    def __init__(self, text, ctx, needs_ok):
        self.toks = []
        pos = 0
        text = text.strip()
        if text.startswith("${{") and text.endswith("}}"):
            text = text[3:-2]
        while pos < len(text):
            if text[pos:].strip() == "":
                break
            m = TOKEN.match(text, pos)
            if not m or m.end() == pos:
                raise SyntaxError(f"unsupported expression near: {text[pos:]!r}")
            kind = m.lastgroup
            self.toks.append((kind, m.group(kind)))
            pos = m.end()
        self.i = 0
        self.ctx = ctx
        self.needs_ok = needs_ok
        self.status_called = False

    def peek(self):
        return self.toks[self.i] if self.i < len(self.toks) else (None, None)

    def take(self, value=None):
        tok = self.peek()
        if value is not None and tok[1] != value:
            raise SyntaxError(f"expected {value!r}, got {tok[1]!r}")
        self.i += 1
        return tok

    def parse(self):
        v = self.or_()
        if self.i != len(self.toks):
            raise SyntaxError(f"trailing tokens: {self.toks[self.i:]}")
        return v

    def or_(self):
        v = self.and_()
        while self.peek()[1] == "||":
            self.take()
            r = self.and_()
            v = v if truthy(v) else r
        return v

    def and_(self):
        v = self.unary()
        while self.peek()[1] == "&&":
            self.take()
            r = self.unary()
            v = r if truthy(v) else v
        return v

    def unary(self):
        if self.peek()[1] == "!":
            self.take()
            return not truthy(self.unary())
        return self.cmp()

    def cmp(self):
        v = self.primary()
        if self.peek()[1] in ("==", "!="):
            op = self.take()[1]
            r = self.primary()
            eq = norm(v) == norm(r)
            return eq if op == "==" else not eq
        return v

    def primary(self):
        kind, val = self.take()
        if val == "(" and kind == "op":
            v = self.or_()
            self.take(")")
            return v
        if kind == "str":
            return val[1:-1].replace("''", "'")
        if kind == "num":
            return int(val)
        if kind == "id":
            if self.peek()[1] == "(":
                self.take("(")
                args = []
                while self.peek()[1] != ")":
                    args.append(self.or_())
                    if self.peek()[1] == ",":
                        self.take()
                self.take(")")
                return self.call(val, args)
            if val in ("true", "false"):
                return val == "true"
            return lookup(self.ctx, val)
        raise SyntaxError(f"unexpected token {val!r}")

    def call(self, name, args):
        if name in STATUS:
            self.status_called = True
            return {"success": self.needs_ok, "always": True, "failure": False, "cancelled": False}[name]
        if name == "startsWith":
            return str(args[0] or "").lower().startswith(str(args[1] or "").lower())
        if name == "contains":
            return str(args[1] or "").lower() in str(args[0] or "").lower()
        if name == "format":
            out = str(args[0])
            for k, a in enumerate(args[1:]):
                out = out.replace("{%d}" % k, str(a))
            return out
        raise SyntaxError(f"unsupported function {name}()")


def lookup(ctx, path):
    cur = ctx
    for part in path.split("."):
        if not isinstance(cur, dict) or part not in cur:
            return ""
        cur = cur[part]
    return cur


def norm(v):
    return v.lower() if isinstance(v, str) else v


def truthy(v):
    return bool(v)


def evaluate(cond, ctx, needs_ok):
    """Condition d'un job ou d'une étape ; sans fonction de statut, success() implicite."""
    if cond is None:
        return needs_ok
    if isinstance(cond, bool):
        return cond and needs_ok
    p = Parser(str(cond), ctx, needs_ok)
    v = truthy(p.parse())
    return v if p.status_called else (needs_ok and v)


def main():
    wf = json.load(open(sys.argv[1]))
    ctx = json.load(open(sys.argv[2]))
    active = {}
    ancestors = {}
    for name, job in wf["jobs"].items():
        needs = job.get("needs", [])
        if isinstance(needs, str):
            needs = [needs]
        chain = set(needs)
        for n in needs:
            chain |= ancestors.get(n, set())
        ancestors[name] = chain
        ok = all(active.get(n, False) for n in chain)
        ctx["needs"] = {
            n: {
                "result": "success" if active.get(n, False) else "skipped",
                "outputs": ctx.get("job_outputs", {}).get(n, {}),
            }
            for n in needs
        }
        try:
            on = evaluate(job.get("if"), ctx, ok)
        except SyntaxError as e:
            print(f"job {name}: {e}", file=sys.stderr)
            sys.exit(2)
        active[name] = on
        if not on:
            continue
        steps = []
        for st in job.get("steps", []):
            label = st.get("id")
            uses = st.get("uses", "")
            if not label and uses.startswith("domestik-io/domestik-ci/actions/"):
                label = uses.split("/")[3].split("@")[0]
            try:
                st_on = evaluate(st.get("if"), ctx, True)
            except SyntaxError as e:
                print(f"job {name} step {label}: {e}", file=sys.stderr)
                sys.exit(2)
            if st_on and label:
                steps.append(label)
        line = name
        if job.get("environment"):
            env = job["environment"]
            line += f" [environment {env if isinstance(env, str) else env.get('name')}]"
        if "always()" in str(job.get("if")):
            line += " [always]"
        elif needs:
            line += f" [needs {','.join(needs)}]"
        if steps:
            line += " : " + ", ".join(steps)
        print(line)


if __name__ == "__main__":
    main()
