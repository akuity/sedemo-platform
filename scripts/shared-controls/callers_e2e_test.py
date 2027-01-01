#!/usr/bin/env python3
"""Checks that the caller guide's two example Stages fit the shared control tasks.

Reads the real kargo-shared/controls/README.md and task files, offline. Then it
breaks the examples in twenty-two ways and checks that each fault is found.
Needs only yq (mikefarah v4). Run it from anywhere.
"""
import copy
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

CONTROLS = Path(__file__).resolve().parents[2] / "kargo-shared" / "controls"
GATES = ["gate-approval", "gate-snow", "gate-jira"]
TASKS = ["controls-release-form", "controls-checks", *GATES,
         "controls-break-glass", "controls-record"]
MODES = ["imageScan", "policyCheck", "ciEvidence", "secretScan", "signature"]
CHECKS = {
    "a": "is one kind: Stage with promotion steps",
    "b": "calls only tasks that exist, as ClusterPromotionTask, each with its own alias",
    "c": "passes every required var, with a value",
    "d": "passes no var the task doesn't declare",
    "e": "reads only outputs that an earlier step produces",
    "f": "reads another task's output with ?. and a ?? fallback",
    "g": 'quotes every "on", "off" and other boolean word',
    "h": "passes the form's note on exactly as typed",
    "i": "has every if of its own as success() or success() && ( ... )",
    "j": "calls the controls before any step that isn't a preparing step",
    "k": "has break glass and the record when the release type comes from the form",
    "m": "sets no Stage-level var that a task declares",
    "l": "gives the record its approver from the gate and its authorizer from break glass",
    "shape": "calls the right tasks in the right order",
}
# A read of a step's output: alias in quotes, optional ?, then the field.
READ = re.compile(r"(?<![\w.])outputs\[\s*'([^']+)'\s*\](\?)?\.(\w+)")
ANY_READ = re.compile(r"(?<![\w.])outputs\b")
FALLBACK = re.compile(r"\s*\?\?\s*(?!''|\"\")[^\s})]")
# A bare word that Kubernetes (YAML 1.1) reads as a boolean.
BARE_BOOLEAN = re.compile(
    r"\bvalue[\"']?:\s+(on|off|yes|no|y|n|true|false)(?=[ \t]*(?:$|[,}]|[ \t]#))",
    re.IGNORECASE | re.MULTILINE)

# Steps that only prepare files in the working directory, so may come first.
PREPARING = ["git-clone", "helm-template", "kustomize-build"]
# Forms of an if, as YAML, that check i must accept and must refuse.
SAFE_IFS = {
    "success() alone": "if: ${{ success() }}",
    "one bracketed condition": "if: ${{ success() && (vars.region == 'eu') }}",
    "nested brackets with || inside, in YAML quotes":
        """if: "${{ success() && (vars.region == 'eu' || (vars.region == 'us' && vars.wave in ['1', '2'])) }}\"""",
    "a folded block with a bracket inside a quoted text":
        "if: >-\n  ${{ success()\n  && (vars.note != ')' || vars.force == 'yes') }}",
    "a // inside a quoted text": "if: ${{ success() && (vars.url == 'https://example.com/a') }}",
}
UNSAFE_IFS = {
    "an || after an unbracketed condition": "if: ${{ success() && vars.region == 'eu' || vars.region == 'us' }}",
    "a ? : after an unbracketed condition": 'if: "${{ success() && vars.canary ? false : true }}"',
    "a bracket that closes before an ||": "if: ${{ success() && (vars.a) || (vars.b) }}",
    "a bracket closed only inside a quoted text": "if: ${{ success() && (vars.a == ')') || true }}",
    "a bracket that never closes": "if: ${{ success() && (vars.a == 'x' }}",
    "a quoted text that never ends": "if: ${{ success() && (vars.a == 'x) }}",
    "always()": "if: ${{ always() }}",
    "success() joined with ||": "if: ${{ success() || (vars.a) }}",
    "two expressions": "if: ${{ success() && (vars.a) }} ${{ vars.b }}",
    "no expression": "if: \"true\"",
    "quote marks inside /* */ comments":
        "if: ${{ success() && (vars.region == 'eu' /* don't add ap */)"
        " || (vars.region == 'us' /* don't add ap */) }}",
    "brackets inside /* */ comments": "if: ${{ success() && (vars.a /* ( */) || (vars.b /* ) */) }}",
    "quote marks inside // comments":
        "if: |-\n  ${{ success() && (vars.a // don't\n  ) || (vars.b // don't\n  ) }}",
    "brackets inside // comments":
        "if: |-\n  ${{ success() && (vars.a // (\n  ) || (vars.b // )\n  ) }}",
}

passed = failed = 0


def report(description, faults):
    """Print one PASS or FAIL line; faults is a list of texts, empty when fine."""
    global passed, failed
    if faults:
        failed += 1
        print(f"  FAIL  {description}")
        for fault in faults:
            print(f"        {fault}")
    else:
        passed += 1
        print(f"  PASS  {description}")


def finish():
    print(f"\n{passed} passed, {failed} failed.")
    sys.exit(1 if failed else 0)


def yq(expression, text):
    """Run yq on YAML text; ValueError when it isn't exactly one document."""
    run = subprocess.run(["yq", "-o=json", expression, "-"], input=text,
                         capture_output=True, text=True, check=False)
    if run.returncode:
        raise ValueError(f"yq: {run.stderr.strip()}")
    return json.loads(run.stdout)


def load_task(name):
    """Return the task's required vars, all its vars and its output fields."""
    task = yq(".", (CONTROLS / f"{name}.yaml").read_text(encoding="utf-8"))
    if task["metadata"]["name"] != name:
        raise ValueError(f"metadata.name is {task['metadata']['name']}, not {name}")
    declared = task["spec"]["vars"]
    output = [s for s in task["spec"]["steps"] if s.get("as") == "output"]
    return {
        "required": [v["name"] for v in declared if "value" not in v],
        "vars": [v["name"] for v in declared],
        "outputs": list(output[0]["config"]) if output else [],
    }


def extract(readme, name):
    """Return the text of the yaml block right after the example's marker."""
    marker = re.escape(f"<!-- example: {name} -->")
    found = re.findall(rf"^{marker}\n```yaml\n(.*?)^```$", readme, re.S | re.M)
    if len(found) != 1:
        raise ValueError(f"{len(found)} yaml blocks follow the {name} marker, expected 1")
    return found[0]


def strings(node):
    """Yield every string in parsed YAML."""
    if isinstance(node, str):
        yield node
    elif isinstance(node, dict):
        for value in node.values():
            yield from strings(value)
    elif isinstance(node, list):
        for value in node:
            yield from strings(value)


def called(step):
    return (step.get("task") or {}).get("name")


def var_values(step):
    return {v.get("name"): v.get("value") for v in step.get("vars") or []}


def check_calls(steps, tasks, faults):
    """Checks b, c and d: the task calls and their vars."""
    aliases = [s["as"] for s in steps if s.get("as")]
    for alias in sorted({a for a in aliases if aliases.count(a) > 1}):
        faults["b"].append(f"alias {alias} is used twice")
    for step in (s for s in steps if "task" in s):
        name = called(step)
        if step["task"].get("kind") != "ClusterPromotionTask":
            faults["b"].append(f"{name}: kind is not ClusterPromotionTask")
        if not step.get("as"):
            faults["b"].append(f"{name}: the call has no alias")
        if name not in tasks:
            faults["b"].append(f"unknown task {name}")
            continue
        values = var_values(step)
        for var in tasks[name]["required"]:
            if values.get(var) is None or not str(values[var]).strip():
                faults["c"].append(f"{name}: required var {var} is missing or empty")
        for var in values:
            if var not in tasks[name]["vars"]:
                faults["d"].append(f"{name}: unknown var {var}")


def check_reads(steps, tasks, faults):
    """Checks e and f: every read of another step's output."""
    earlier = {}
    for step in steps:
        for text in strings(step):
            reads = list(READ.finditer(text))
            if len(reads) != len(ANY_READ.findall(text)):
                faults["e"].append(f"a read this test can't follow: {text}")
            for read in reads:
                alias, safe, field = read.groups()
                if alias not in earlier:
                    faults["e"].append(f"no earlier step has the alias {alias}")
                    continue
                task = earlier[alias]
                if task is None:
                    continue  # a plain step, not a task call
                if task in tasks and field not in tasks[task]["outputs"]:
                    faults["e"].append(f"{task} has no output {field}")
                if not safe:
                    faults["f"].append(f"{alias}.{field} is read without ?.")
                if not FALLBACK.match(text, read.end()):
                    faults["f"].append(f"{alias}.{field} has no ?? fallback")
        if step.get("as"):
            earlier[step["as"]] = called(step)


def check_modes(raw, faults):
    """Check g: on the raw text, because yq reads a bare on as text."""
    for word in BARE_BOOLEAN.finditer(raw):
        line = raw.count("\n", 0, word.start(1)) + 1
        faults["g"].append(f"line {line}: bare {word.group(1)} needs quotes")


def check_quoted_modes(raw, faults):
    """Check g, prod-stage only: the five modes are "on" or "off" in quotes."""
    written = yq("[.spec.promotionTemplate.spec.steps[] | select(.task) | .task.name as $t"
                 ' | .vars[] | {"task": $t, "var": .name, "value": .value,'
                 ' "style": (.value | style)}]', raw)
    for task in ("controls-checks", "controls-break-glass"):
        for mode in MODES:
            found = [(w["value"], w["style"]) for w in written
                     if w["task"] == task and w["var"] == mode]
            if found not in ([("on", "double")], [("off", "double")]):
                faults["g"].append(f'{task}: {mode} is not "on" or "off" in quotes')


def check_note(steps, faults):
    """Check h: every var that reads the form's note keeps it as typed."""
    for form in (s.get("as") for s in steps if called(s) == "controls-release-form"):
        read = f"outputs['{form}']"
        exact = re.compile(r"""\$\{\{ '"' \+ string\(""" + re.escape(read)
                           + r"""\?\.note \?\? '[^'"]+'\) \+ '"' \}\}""")
        for step in steps:
            for var, value in var_values(step).items():
                text = " ".join(str(value).split())
                reads_note = any(r.group(1) == form and r.group(3) == "note"
                                 for r in READ.finditer(text))
                if reads_note and not exact.fullmatch(text):
                    faults["h"].append(f"{called(step)}: {var} changes the note: {text}")


def guarded(text):
    """True for ${{ success() }} or ${{ success() && ( ... ) }}, the bracket closing last.

    Anything this can't read for certain is refused. In an expression only
    quoted text ('...', "...", `...`, also after b) and comments can hold a
    bracket or a quote mark that doesn't count. Quoted text is followed here;
    a comment (// or /* */) outside quoted text is refused.
    """
    text = " ".join(str(text).split())
    if not (text.startswith("${{ ") and text.endswith(" }}")):
        return False
    body = text[4:-3].strip()
    if "${{" in body or "}}" in body:
        return False
    if body == "success()":
        return True
    start = "success() && "
    if not body.startswith(start + "("):
        return False
    depth, quote, at = 0, None, len(start)
    while at < len(body):
        char = body[at]
        if quote:
            if char == "\\" and quote != "`":
                at += 1
            elif char == quote:
                quote = None
        elif char == "/" and body[at + 1:at + 2] in ("/", "*"):
            return False
        elif char in "'\"`":
            quote = char
        elif char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
            if depth == 0:
                return at == len(body) - 1
        at += 1
    return False


def test_guarded():
    """Check i's reading of an if, on YAML forms it must accept and refuse."""
    for wanted, forms in ((True, SAFE_IFS), (False, UNSAFE_IFS)):
        for description, text in forms.items():
            try:
                value = yq(".if", text)
                fine = isinstance(value, str) and guarded(value) is wanted
            except ValueError as error:
                value, fine = str(error), False
            report(f"check i {'accepts' if wanted else 'refuses'}: {description}",
                   [] if fine else [f"read as: {value}"])


def check_own_steps(steps, faults):
    """Checks i and j: the caller's own steps can't run after a failed control."""
    last_call = max((n for n, s in enumerate(steps) if "task" in s), default=-1)
    for number, step in enumerate(steps):
        if "task" in step:
            continue
        name = step.get("as") or step.get("uses")
        text = " ".join(str(step.get("if", "")).split())
        if "if" in step and not guarded(text):
            faults["i"].append(f"{name}: if is not success() or success() && ( ... ): {text}")
        if number < last_call and step.get("uses") not in PREPARING:
            faults["j"].append(f"{name} comes before a control")


def reads_only(value, alias, field):
    """True when the value is one read of that alias and field, ?? 'none', no more."""
    return " ".join(str(value).split()) == f"${{{{ outputs['{alias}']?.{field} ?? 'none' }}}}"


def check_release_type(spec, steps, tasks, faults):
    """Checks k, l and m: who may skip a control, and what the record is told."""
    alias = {}
    for step in steps:
        name = "gate" if called(step) in GATES else called(step)
        if name and step.get("as"):
            alias.setdefault(name, step["as"])
    calls = [called(s) for s in steps if "task" in s]
    form = alias.get("controls-release-form")
    wanted = f"${{{{ outputs['{form}']?.type ?? 'none' }}}}" if form else "normal"
    for step in steps:
        name = called(step)
        if name in tasks and "releaseType" in tasks[name]["vars"]:
            given = var_values(step).get("releaseType")
            if given is None:
                faults["k"].append(f"{name}: releaseType is not passed on the call")
            elif " ".join(str(given).split()) != wanted:
                faults["k"].append(f"{name}: releaseType is not {wanted}")
        if name == "controls-record":
            values = var_values(step)
            if not reads_only(values.get("approvedBy"), alias.get("gate"), "approvedBy"):
                faults["l"].append("approvedBy is not the gate's approvedBy")
            if not reads_only(values.get("authorizedBy"),
                              alias.get("controls-break-glass"), "authorizedBy"):
                faults["l"].append("authorizedBy is not break glass's authorizedBy")
    if form:
        for needed in ("controls-break-glass", "controls-record"):
            if needed not in calls:
                faults["k"].append(f"the form is called, but {needed} is not")
    declared = {var for name in calls if name in tasks for var in tasks[name]["vars"]}
    # Kargo joins the two lists, and either replaces a task var's default.
    places = {"spec.vars": spec.get("vars"),
              "spec.promotionTemplate.spec.vars": spec["promotionTemplate"]["spec"].get("vars")}
    for place, stage_vars in places.items():
        for var in stage_vars or []:
            if var.get("name") in declared:
                faults["m"].append(f"{place}: {var.get('name')} is also a task var")


def check_prod_shape(steps, tasks, faults):
    """The order of the calls, a deploy step after them, and the note passed on."""
    calls = [called(s) for s in steps if "task" in s]
    order = ["gate" if name in GATES else name for name in calls]
    if order != ["controls-release-form", "controls-checks", "gate",
                 "controls-break-glass", "controls-record"]:
        faults["shape"].append(f"the calls are {calls}")
    if "task" in steps[-1]:
        faults["shape"].append("no deploy step after the last control")
    for step in steps:
        name = called(step)
        takes_note = name in tasks and "note" in tasks[name]["vars"]
        if takes_note and "?.note" not in str(var_values(step).get("note")):
            faults["h"].append(f"{name}: the form's note is not passed on")


def check_example(name, raw, stage, tasks):
    """Return the faults of one example, listed under the check that found them."""
    faults = {check: [] for check in CHECKS}
    spec = stage.get("spec") if isinstance(stage, dict) else None
    steps = ((spec or {}).get("promotionTemplate") or {}).get("spec", {}).get("steps")
    if not steps or stage.get("kind") != "Stage":
        faults["a"].append("not a Stage with promotion steps")
        return faults
    check_calls(steps, tasks, faults)
    check_reads(steps, tasks, faults)
    check_modes(raw, faults)
    check_note(steps, faults)
    check_own_steps(steps, faults)
    check_release_type(stage["spec"], steps, tasks, faults)
    if name == "prod-stage":
        check_quoted_modes(raw, faults)
        check_prod_shape(steps, tasks, faults)
    else:
        calls = [called(s) for s in steps if "task" in s]
        if len(calls) != 1 or calls[0] not in GATES:
            faults["shape"].append(f"expected one gate, the calls are {calls}")
    return faults


def set_var(stage, task, name, value):
    """Set a var on the call of that task; None removes it."""
    steps = stage["spec"]["promotionTemplate"]["spec"]["steps"]
    step = next(s for s in steps if called(s) == task)
    step["vars"] = [v for v in step["vars"] if v["name"] != name]
    if value is not None:
        step["vars"].append({"name": name, "value": value})


def rename_task(stage, old, new):
    steps = stage["spec"]["promotionTemplate"]["spec"]["steps"]
    next(s for s in steps if called(s) == old)["task"]["name"] = new


def own_step(stage, number, **changes):
    """Change the caller's own step with that number, counted from the end."""
    steps = stage["spec"]["promotionTemplate"]["spec"]["steps"]
    own = [s for s in steps if "task" not in s]
    own[number].update(changes)


def deploy_first(stage):
    steps = stage["spec"]["promotionTemplate"]["spec"]["steps"]
    steps.insert(0, steps.pop())


def drop_record(stage):
    spec = stage["spec"]["promotionTemplate"]["spec"]
    spec["steps"] = [s for s in spec["steps"] if called(s) != "controls-record"]


def test_gate_only_faults(raw, stage, tasks):
    """Break the gate-only example one way at a time; each must be reported."""
    gate = "gate-approval"
    cases = [
        ("releaseType not passed on the gate call", "k", "releaseType is not passed on the call",
         lambda s: set_var(s, gate, "releaseType", None)),
        ("the form's type passed to a gate on a Stage without the form", "k",
         "gate-approval: releaseType is not normal",
         lambda s: set_var(s, gate, "releaseType", "${{ outputs['form']?.type ?? 'none' }}")),
    ]
    for description, check, expected, change in cases:
        broken = copy.deepcopy(stage)
        change(broken)
        found = check_example("gate-only", raw, broken, tasks)[check]
        report(f"fault found: {description}",
               [] if any(expected in fault for fault in found)
               else [f"check {check} did not report it; it reported {found}"])


def test_faults(raw, stage, tasks):
    """Break the prod-stage example one way at a time; each must be reported."""
    record = "controls-record"
    bare_on = raw.replace('value: "on"', "value: on", 1)
    # description, check that must report it, text of the fault, change, raw text
    cases = [
        ("a required var removed", "c", "required var approvedBy is missing",
         lambda s: set_var(s, record, "approvedBy", None), raw),
        ("an unknown var added", "d", "unknown var aprovedBy",
         lambda s: set_var(s, record, "aprovedBy", "someone"), raw),
        ("an unknown task name", "b", "unknown task controls-recrod",
         lambda s: rename_task(s, record, "controls-recrod"), raw),
        ("a read of an output the task doesn't produce", "e", "has no output approver",
         lambda s: set_var(s, record, "approvedBy",
                           "${{ outputs['gate']?.approver ?? 'none' }}"), raw),
        ("a read without ?.", "f", "gate.approvedBy is read without ?.",
         lambda s: set_var(s, record, "approvedBy",
                           "${{ outputs['gate'].approvedBy ?? 'none' }}"), raw),
        ("a bare on in the raw text", "g", "bare on needs quotes",
         lambda s: None, bare_on),
        ("the note passed through quote()", "h", f"{record}: note changes the note",
         lambda s: set_var(s, record, "note",
                           "${{ quote(outputs['form']?.note ?? 'none') }}"), raw),
        ("a deploy step with an if that lacks success()", "i", "if is not success() or",
         lambda s: own_step(s, -1, **{"if": "${{ vars.region == 'eu' }}"}), raw),
        ("a deploy step with an || after an unbracketed condition", "i", "if is not success() or",
         lambda s: own_step(s, -1, **{
             "if": "${{ success() && vars.region == 'eu' || vars.region == 'us' }}"}), raw),
        ("a deploy step with a ? : after an unbracketed condition", "i", "if is not success() or",
         lambda s: own_step(s, -1, **{"if": "${{ success() && vars.canary ? false : true }}"}), raw),
        ("a deploy step with a bracket that closes before an ||", "i", "if is not success() or",
         lambda s: own_step(s, -1, **{"if": "${{ success() && (vars.a) || (vars.b) }}"}), raw),
        ("the checks called without releaseType", "k",
         "controls-checks: releaseType is not passed on the call",
         lambda s: set_var(s, "controls-checks", "releaseType", None), raw),
        ("the checks told a fixed release type", "k", "controls-checks: releaseType is not ${{",
         lambda s: set_var(s, "controls-checks", "releaseType", "emergency"), raw),
        ("the form without the record", "k", "the form is called, but controls-record is not",
         drop_record, raw),
        ("a var in the promotionTemplate's vars with the name of a task var", "m",
         "spec.promotionTemplate.spec.vars: approvedStatus is also a task var",
         lambda s: s["spec"]["promotionTemplate"]["spec"].update(
             {"vars": [{"name": "approvedStatus", "value": "Open"}]}), raw),
        ("a var in the Stage's spec.vars with the name of a task var", "m",
         "spec.vars: approvedStatus is also a task var",
         lambda s: s["spec"].update(
             {"vars": [{"name": "approvedStatus", "value": "To Do"}]}), raw),
        ("a deploy step before the controls", "j", "argocd-update comes before a control",
         deploy_first, raw),
        ("the record told a fixed approver", "l", "approvedBy is not the gate's approvedBy",
         lambda s: set_var(s, record, "approvedBy", "release-bot"), raw),
        ("text round the record's approver", "l", "approvedBy is not the gate's approvedBy",
         lambda s: set_var(s, record, "approvedBy",
                           "by ${{ outputs['gate']?.approvedBy ?? 'none' }}"), raw),
        ("the record's authorizer read from the gate", "l",
         "authorizedBy is not break glass's authorizedBy",
         lambda s: set_var(s, record, "authorizedBy",
                           "${{ outputs['gate']?.approvedBy ?? 'none' }}"), raw),
    ]
    for description, check, expected, change, text in cases:
        broken = copy.deepcopy(stage)
        change(broken)
        if broken == stage and text == raw:
            report(f"fault found: {description}", ["the example was not changed"])
            continue
        found = check_example("prod-stage", text, broken, tasks)[check]
        report(f"fault found: {description}",
               [] if any(expected in fault for fault in found)
               else [f"check {check} did not report it; it reported {found}"])


def main():
    if not shutil.which("yq"):
        report("yq is installed", ["not found on PATH"])
        finish()

    tasks = {}
    for name in TASKS:
        try:
            tasks[name] = load_task(name)
            report(f"{name}.yaml can be read", [])
        except (OSError, ValueError, KeyError, TypeError) as error:
            report(f"{name}.yaml can be read", [repr(error)])

    try:
        readme = (CONTROLS / "README.md").read_text(encoding="utf-8")
    except OSError as error:
        report("the caller guide can be read", [str(error)])
        finish()

    for name in ("prod-stage", "gate-only"):
        try:
            raw = extract(readme, name)
            stage = yq(".", raw)
        except ValueError as error:
            report(f"{name}: the example can be read", [str(error)])
            continue
        report(f"{name}: the example can be read", [])
        faults = check_example(name, raw, stage, tasks)
        for check, description in CHECKS.items():
            report(f"{name}: {description}", faults[check])
        if name == "prod-stage" and not faults["a"]:
            test_faults(raw, stage, tasks)
        if name == "gate-only" and not faults["a"]:
            test_gate_only_faults(raw, stage, tasks)
    test_guarded()
    finish()


if __name__ == "__main__":
    main()
