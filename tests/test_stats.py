"""Tests of scripts/lib/factory-stats.py on a small made-up task."""
import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("stats", ROOT / "scripts/lib/factory-stats.py")
stats = importlib.util.module_from_spec(spec)
spec.loader.exec_module(stats)

T0 = stats.stamp("2027-01-01T12:00:00Z")


def at(minute: float) -> str:
    return stats.datetime.fromtimestamp(T0 + minute * 60, stats.datetime.now().astimezone().tzinfo).isoformat()


def prompt(minute, text="go"):
    return {"type": "user", "timestamp": at(minute), "message": {"content": text}}


def end(minute):
    return {"type": "system", "subtype": "turn_duration", "timestamp": at(minute)}


class Measure(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        os.environ["CLAUDE_CONFIG_DIR"] = self.dir.name
        self.logs = Path(self.dir.name) / "projects" / "-work-demo"
        self.logs.mkdir(parents=True)

    def session(self, name, role, *records, project="/work/demo"):
        first = prompt(-60, f"You are {role} (Some title (second)) on the Herdr software "
                            f"factory team, working in {project}.\nMore")
        lines = [first, end(-59), *records]
        (self.logs / f"{name}.jsonl").write_text(
            "\n".join(json.dumps(r, separators=(",", ":")) for r in lines) + "\n{half a li")

    def measure(self, asleep=(), until=60):
        result = stats.measure(stats.agent_logs("/work/demo", T0),
                               [(T0 + a * 60, T0 + b * 60) for a, b in asleep], {}, T0, T0 + until * 60)
        return [round(result[k] / 60) for k in ("awake", "build", "check", "foreman", "idle", "asleep")]

    def test_every_minute_counts_once(self):
        self.session("a", "orchestrator", prompt(0), end(50))
        self.session("b", "dev-1", prompt(5), end(25))
        self.session("c", "reviewer-2", prompt(20), end(40))
        self.assertEqual(self.measure(), [60, 20, 15, 15, 10, 0])

    def test_sleep_is_left_out_everywhere(self):
        self.session("b", "dev-1", prompt(0), end(40))
        self.assertEqual(self.measure(asleep=[(10, 30)]), [40, 20, 0, 0, 20, 20])

    def test_agents_of_another_project_do_not_count(self):
        self.session("b", "dev-1", prompt(0), end(40), project="/work/other")
        self.assertEqual(stats.agent_logs("/work/demo", T0), {})

    def test_two_sessions_of_one_role_are_joined(self):
        self.session("b", "dev-1", prompt(0), end(10))
        self.session("c", "dev-1", prompt(20), end(30))
        self.assertEqual(self.measure()[1], 20)

    def test_command_time_and_context(self):
        self.session("b", "qa", prompt(0), {
            "type": "assistant", "timestamp": at(1), "message": {
                "id": "m", "usage": {"input_tokens": 5, "cache_read_input_tokens": 995},
                "content": [{"type": "tool_use", "name": "Bash", "id": "x"}]},
        }, {
            "type": "user", "timestamp": at(9), "message": {
                "content": [{"type": "tool_result", "tool_use_id": "x"}]},
        }, end(10))
        log = stats.agent_logs("/work/demo", T0)["qa"][0]
        self.assertEqual(log["commands"], [(T0 + 60, T0 + 540)])
        self.assertEqual([size for _, size in log["context"]], [1000])


class Sources(unittest.TestCase):
    def test_sleep_log(self):
        log = "\n".join([
            "2027-01-01 10:00:00 +0000 Sleep               \tEntering Sleep state due to 'Idle Sleep'",
            "2027-01-01 10:00:01 +0000 Wake Requests       \t[process=dasd]",
            "2027-01-01 10:10:00 +0000 DarkWake            \tDarkWake from Deep Idle",   # short: still asleep
            "2027-01-01 10:10:45 +0000 Sleep               \tEntering Sleep state due to 'Maintenance Sleep'",
            "2027-01-01 10:20:00 +0000 DarkWake            \tDarkWake from Deep Idle",   # long: agents work
            "2027-01-01 10:26:00 +0000 Sleep               \tEntering Sleep state due to 'Maintenance Sleep'",
            "2027-01-01 10:30:00 +0000 Wake                \tWake from Deep Idle",
        ])
        self.assertEqual([(b - a) / 60 for a, b in stats.sleep_intervals(log)], [20, 4])

    def test_latest_run_of_a_task(self):
        with tempfile.TemporaryDirectory() as folder:
            events = Path(folder) / "events.tsv"
            events.write_text("".join(f"2027-01-01T1{h}:00:00Z\t{task}\t{event}\n" for h, task, event in [
                (0, "a", "intake"), (1, "a", "closed"), (2, "b", "intake"),
                (3, "a", "intake"), (3, "a", "fresh"), (4, "a", "gate"), (5, "a", "closed")]))
            self.assertEqual(stats.task_window(events, "a"),
                             (stats.stamp("2027-01-01T13:00:00Z"), stats.stamp("2027-01-01T15:00:00Z"), True))
            self.assertEqual(stats.task_window(events, "b")[1], None)

    def test_measuring_again_replaces_the_row(self):
        with tempfile.TemporaryDirectory() as folder:
            store = Path(folder) / "stats" / "times.csv"
            row = dict.fromkeys(stats.FIELDS, "1") | {"task": "a", "start": "2027-01-01 10:00"}
            stats.save_row(store, row)
            stats.save_row(store, row | {"minutes": "2"})
            self.assertEqual([r["minutes"] for r in stats.read_rows(store)], ["2"])


if __name__ == "__main__":
    unittest.main()
