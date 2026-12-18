#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""How often a coding agent with the Carryseed skill gets a task done on a device.

    tests/agent/run.py [-n RUNS] [-t TASK]... [--agent 'COMMAND {prompt}']

For each task of tasks.json this starts the agent anew in an empty folder that holds only the
skill (skills/carryseed/SKILL.md, as a project skill), gives it the task's prompt, and then
judges by the device itself: the app in front and the text on the screen, as `carryseed screen`
tells them, and for a question the agent's answer. It prints each run and the share that passed.

A task: "prompt" ({token} becomes a number made for the run, so that an earlier run's leftovers
do not pass), and what must hold afterwards: "answer" (a pattern in the agent's answer), "app"
(the bundle identifier in front), "screen" (a pattern in the screen's text).

It needs a running iPhone in Carryseed with both of Settings > Agents' switches on, the
`carryseed` command on the PATH (or CARRYSEED=path), and the agent's command (default: Claude
Code, `claude`). It is run by hand: every run spends the agent's model on a few dozen requests.
Each run starts from the Home Screen; what the tasks make (notes, reminders) stays on the device.
"""
import argparse
import json
import os
import random
import re
import shlex
import shutil
import string
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SKILL = HERE.parent.parent / "skills/carryseed/SKILL.md"
# (The command by its name and by its path: an agent may call it either way.)
AGENT = 'claude -p {prompt} --allowedTools "Bash(carryseed:*),Bash({carryseed}:*),Read,Skill" --model sonnet'


def carryseed(command, *arguments):
    done = subprocess.run([command, *arguments], capture_output=True, text=True, timeout=120)
    try:
        return json.loads(done.stdout)
    except ValueError:
        return {"ok": False, "error": (done.stderr or done.stdout).strip()}


def judge(task, token, answer, screen):
    """Why a run failed, or None."""
    def pattern(key):
        return task[key].replace("{token}", token)
    if "answer" in task and not re.search(pattern("answer"), answer):
        return "the answer lacks " + pattern("answer")
    if "app" in task and screen.get("app") != task["app"]:
        return f"in front is {screen.get('app')!r}, not {task['app']}"
    if "screen" in task:
        text = "\n".join(item["text"] for item in screen.get("texts", []))
        if not re.search(pattern("screen"), text):
            return "the screen lacks " + pattern("screen")
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("-n", type=int, default=1, help="runs of each task (default 1)")
    parser.add_argument("-t", action="append", help="only this task (may repeat)")
    parser.add_argument("--agent", default=AGENT,
                        help="the agent's command; {prompt} is the task, {carryseed} the command's path")
    parser.add_argument("-v", action="store_true", help="after a failed run, print the end of the agent's answer")
    parser.add_argument("--timeout", type=int, default=420, help="seconds a run may take")
    options = parser.parse_args()
    command = os.environ.get("CARRYSEED") or shutil.which("carryseed")
    if not command:
        sys.exit("No carryseed command on the PATH (or set CARRYSEED).")
    devices = carryseed(command, "devices")
    if not devices.get("ok") or not devices.get("actions"):
        sys.exit(devices.get("error") or "Turn on \"Let agents control devices\" in Carryseed's Settings > Agents.")
    tasks = [t for t in json.loads((HERE / "tasks.json").read_text()) if not options.t or t["name"] in options.t]
    environment = dict(os.environ, PATH=str(Path(command).parent) + os.pathsep + os.environ.get("PATH", ""))
    environment.pop("CARRYSEED", None)  # the agent is to find `carryseed` on the PATH, as a user's would
    passed = {}
    for task in tasks:
        for run in range(options.n):
            # (Digits: text recognition misread one letter of a made-up word in 2 of 14 runs.)
            token = "".join(random.choices(string.digits, k=6))
            carryseed(command, "key", "name=home")
            carryseed(command, "key", "name=home")
            started = time.monotonic()
            with tempfile.TemporaryDirectory() as folder:
                skill = Path(folder) / ".claude/skills/carryseed/SKILL.md"
                skill.parent.mkdir(parents=True)
                shutil.copy(SKILL, skill)
                shutil.copy(SKILL, Path(folder) / "AGENTS.md")  # for agents without skills
                prompt = task["prompt"].replace("{token}", token)
                words = [prompt if word == "{prompt}" else word.replace("{carryseed}", command)
                         for word in shlex.split(options.agent)]
                # An agent that ends at once did not work on the task (its service refused it,
                # say): that is not a run. It is started again, three times at most.
                for attempt in range(3):
                    began = time.monotonic()
                    try:
                        done = subprocess.run(words, cwd=folder, env=environment, stdin=subprocess.DEVNULL,
                                              capture_output=True, text=True, timeout=options.timeout)
                        answer, problem = done.stdout + done.stderr, None
                    except subprocess.TimeoutExpired:
                        answer, problem = "", f"no answer in {options.timeout} s"
                        break
                    if done.returncode == 0 and time.monotonic() - began >= 5:
                        break
                    problem = f"the agent ended at once (exit {done.returncode})"
                    time.sleep(10)
            problem = problem or judge(task, token, answer, carryseed(command, "screen", "image=false"))
            passed.setdefault(task["name"], []).append(problem is None)
            print(f"{task['name']:16} run {run + 1}: {'pass' if problem is None else 'FAIL: ' + problem}"
                  f"  ({time.monotonic() - started:.0f} s)", flush=True)
            if problem and options.v:
                print("    the agent said: " + " ".join(answer.split())[-600:], flush=True)
    total = sum(len(runs) for runs in passed.values())
    print(f"\n{sum(sum(runs) for runs in passed.values())} of {total} runs passed")
    for name, runs in passed.items():
        print(f"  {name:16} {sum(runs)}/{len(runs)}")


if __name__ == "__main__":
    main()
