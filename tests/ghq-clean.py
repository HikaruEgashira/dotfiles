#!/usr/bin/env python3
from __future__ import annotations

import datetime as dt
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

script = Path(__file__).resolve().parents[1] / "scripts" / "ghq-clean.py"
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("ghq_clean", script)
ghq_clean = importlib.util.module_from_spec(spec)
assert spec and spec.loader
sys.modules[spec.name] = ghq_clean
spec.loader.exec_module(ghq_clean)


def git(path: Path, *args: str, env: dict[str, str] | None = None) -> bytes:
    return subprocess.run(
        ["git", "-C", str(path), *args],
        check=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env,
    ).stdout


class GhqCleanTest(unittest.TestCase):
    def setUp(self) -> None:
        self.enterContext(patch.dict(os.environ, {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}))
        self.temp = tempfile.TemporaryDirectory()
        self.base = Path(self.temp.name)
        self.ghq = self.base / "ghq" / "github.com"
        self.ghq.mkdir(parents=True)
        self.cache = self.base / "cache" / "metadata.json"
        self.repo = self.ghq / "example" / "sample"
        self.repo.parent.mkdir()
        self.create_repo(self.repo)

    def tearDown(self) -> None:
        self.temp.cleanup()

    def create_repo(self, path: Path, slug: str = "example/sample", commit_time: int = 946684800) -> None:
        path.mkdir(parents=True, exist_ok=True)
        subprocess.run(["git", "init", "--quiet", "-b", "main", str(path)], check=True, capture_output=True)
        git(path, "config", "user.name", "Fixture")
        git(path, "config", "user.email", "fixture@example.invalid")
        git(path, "config", "commit.gpgsign", "false")
        (path / "tracked.txt").write_text("fixture\n", encoding="utf-8")
        git(path, "add", "tracked.txt")
        env = os.environ.copy()
        timestamp = dt.datetime.fromtimestamp(commit_time, tz=dt.timezone.utc).isoformat()
        env.update({"GIT_AUTHOR_DATE": timestamp, "GIT_COMMITTER_DATE": timestamp})
        git(path, "commit", "--quiet", "-m", "fixture", env=env)
        mirror = self.base / "mirrors" / slug.replace("/", "-")
        subprocess.run(["git", "init", "--quiet", "--bare", str(mirror)], check=True, capture_output=True)
        git(path, "remote", "add", "origin", str(mirror))
        git(path, "push", "--quiet", "--set-upstream", "origin", "main")
        git(path, "remote", "set-url", "origin", f"https://github.com/{slug}.git")

    def unpush(self, path: Path) -> None:
        git(path, "update-ref", "-d", "refs/remotes/origin/main")
        git(path, "branch", "--unset-upstream", "main")

    def metadata(self, *, archived: bool = False, pushed_at: int = 946684800, fetched_at: int = 1_000_000_000):
        return ghq_clean.Metadata("fresh", archived, pushed_at, fetched_at)

    def test_origin_parser_rejects_non_github_and_bad_path(self) -> None:
        self.assertEqual(ghq_clean.parse_slug("https://github.com/Example/Repo.git"), "Example/Repo")
        self.assertEqual(ghq_clean.parse_slug("git@github.com:Example/Repo.git"), "Example/Repo")
        self.assertIsNone(ghq_clean.parse_slug("https://github.example/Example/Repo.git"))
        self.assertIsNone(ghq_clean.parse_slug("https://github.com:bad/Example/Repo.git"))
        self.assertIsNone(ghq_clean.parse_slug("http://[invalid/Example/Repo.git"))
        self.assertIsNone(ghq_clean.parse_slug("https://github.com/Example/Repo/tree/main"))

    def test_gypxy_rewrite_preserves_github_identity_and_protections(self) -> None:
        hub = "http://127.0.0.1:9300/"
        direct = ghq_clean.snapshot_repo(self.repo)
        self.assertEqual(direct.slug, "example/sample")
        for prefix in ("https://github.com/", "git@github.com:", "ssh://git@github.com/"):
            git(self.repo, "config", "--add", f"url.{hub}.insteadOf", prefix)
            for suffix in ("", ".git"):
                with self.subTest(prefix=prefix, suffix=suffix):
                    path = f"example/sample{suffix}"
                    git(self.repo, "remote", "set-url", "origin", prefix + path)
                    self.assertEqual(git(self.repo, "remote", "get-url", "origin").decode().strip(), hub + path)
                    self.assertEqual(ghq_clean.snapshot_repo(self.repo), direct)
        (self.repo / "tracked.txt").write_text("modified\n", encoding="utf-8")
        row = ghq_clean.inspect_row(ghq_clean.snapshot_repo(self.repo), self.metadata(archived=True), 14, 2_000_000_000)
        self.assertEqual((row.state, row.reason), ("protected", "dirty"))

    def test_unverified_proxy_origins_are_unknown(self) -> None:
        hub = "http://127.0.0.1:9300/"
        origin = "https://github.com/example/sample.git"
        for configured, effective in (
            (hub + "example/sample.git", hub + "example/sample.git"),
            ("https://example.org/example/sample.git", hub + "example/sample.git"),
            (origin, "https://example.org/example/sample.git"),
            (origin, "http://127.0.0.1:9301/example/sample.git"),
            (origin, "http://localhost:9300/example/sample.git"),
            (origin, hub + "different/sample.git"),
            (origin, hub + "example/other.git"),
            (origin, hub + "example/sample.git?remote=other"),
            ("https://github.com/example/..", hub + "example/.."),
        ):
            with self.subTest(configured=configured, effective=effective):
                git(self.repo, "remote", "set-url", "origin", configured)
                key = f"url.{effective}.insteadOf"
                git(self.repo, "config", key, configured)
                state = ghq_clean.snapshot_repo(self.repo)
                self.assertIsNone(state.slug)
                row = ghq_clean.inspect_row(state, self.metadata(archived=True), 14, 2_000_000_000)
                self.assertEqual(row.state, "unknown")
                git(self.repo, "config", "--unset", key)

    def test_multiple_configured_origins_do_not_establish_proxy_identity(self) -> None:
        git(self.repo, "config", "url.http://127.0.0.1:9300/.insteadOf", "https://github.com/")
        git(self.repo, "config", "--add", "remote.origin.url", "https://github.com/example/other.git")
        self.assertIsNone(ghq_clean.snapshot_repo(self.repo).slug)

    def test_discovery_separates_clone_roots_linked_worktrees_and_other_dirs(self) -> None:
        linked = self.ghq / "example" / "linked"
        linked.mkdir()
        (linked / ".git").write_text("gitdir: ../sample/.git/worktrees/linked\n", encoding="utf-8")
        (self.ghq / "example" / "cache").mkdir()
        roots, linked_count, nonrepo_count = ghq_clean.discover_roots(self.ghq)
        self.assertEqual(roots, [self.repo.resolve()])
        self.assertEqual(linked_count, 1)
        self.assertEqual(nonrepo_count, 1)

    def test_symlinked_git_marker_fails_inventory_closed(self) -> None:
        marker = self.repo / ".git"
        saved_marker = self.repo / ".git.saved"
        marker.rename(saved_marker)
        marker.symlink_to(saved_marker, target_is_directory=True)
        state = ghq_clean.snapshot_repo(self.repo)
        self.assertIn("symlinked", state.error)
        self.assertEqual(
            ghq_clean.inspect_row(state, self.metadata(archived=True), 14, 2_000_000_000).state,
            "unknown",
        )
        with self.assertRaisesRegex(ghq_clean.ScanError, "symlinked .git marker"):
            ghq_clean.discover_roots(self.ghq)

    def test_gh_extension_target_protects_clone(self) -> None:
        extensions = self.base / "gh" / "extensions"
        self.assertEqual(ghq_clean.read_extension_targets(extensions), frozenset())
        extensions.mkdir(parents=True)
        (extensions / "sample").symlink_to(self.repo)
        targets = ghq_clean.read_extension_targets(extensions)
        self.assertEqual(targets, frozenset({str(self.repo.resolve())}))
        meta = self.metadata(archived=True)
        local = ghq_clean.snapshot_repo(self.repo)
        self.assertEqual(ghq_clean.inspect_row(local, meta, 14, 2_000_000_000).state, "candidate")
        row = ghq_clean.inspect_row(local, meta, 14, 2_000_000_000, targets)
        self.assertEqual(row.state, "protected")
        self.assertEqual(row.reason, "gh extension target")
        self.assertEqual(ghq_clean.inspect_row(local, meta, 14, 2_000_000_000, None).state, "unknown")

    def test_dirty_and_linked_worktree_protect_candidate(self) -> None:
        meta = self.metadata(archived=True)
        (self.repo / "tracked.txt").write_text("modified\n", encoding="utf-8")
        dirty = ghq_clean.snapshot_repo(self.repo)
        self.assertEqual(ghq_clean.inspect_row(dirty, meta, 14, 2_000_000_000).state, "protected")

        (self.repo / "tracked.txt").write_text("fixture\n", encoding="utf-8")
        linked = self.base / "active-worktree"
        subprocess.run(
            ["git", "-C", str(self.repo), "worktree", "add", "--quiet", "-b", "active", str(linked)],
            check=True,
            capture_output=True,
        )
        state = ghq_clean.snapshot_repo(self.repo)
        row = ghq_clean.inspect_row(state, meta, 14, 2_000_000_000)
        self.assertEqual(row.state, "protected")
        self.assertEqual(len(state.linked_worktrees), 1)

    def test_apply_prunes_deleted_remote_branch_without_fetch_prune(self) -> None:
        mirror = self.base / "mirrors" / "example-sample"
        origin = "https://github.com/example/sample.git"
        git(self.repo, "switch", "--quiet", "-c", "feature")
        env = os.environ | {"GIT_AUTHOR_DATE": "946684800 +0000", "GIT_COMMITTER_DATE": "946684800 +0000"}
        git(self.repo, "commit", "--quiet", "--allow-empty", "-m", "only here", env=env)
        git(self.repo, "remote", "set-url", "origin", str(mirror))
        git(self.repo, "push", "--quiet", "--set-upstream", "origin", "feature")
        git(self.repo, "remote", "set-url", "origin", origin)
        git(self.repo, "config", "fetch.prune", "false")
        git(mirror, "update-ref", "-d", "refs/heads/feature")

        rewrite = ["-c", f"url.{mirror}.insteadOf={origin}"]
        git(self.repo, *rewrite, "fetch", "--quiet", "origin")
        row = ghq_clean.inspect_row(ghq_clean.snapshot_repo(self.repo), self.metadata(archived=True), 14, 2_000_000_000)
        self.assertEqual(row.state, "candidate")

        real_command = ghq_clean.command

        def local_fetch(argv, timeout=30):
            return real_command([argv[0], *rewrite, *argv[1:]] if "fetch" in argv else argv, timeout)

        with patch.object(ghq_clean, "inspect", return_value=([row], 0, 0)), \
             patch.object(ghq_clean, "command", side_effect=local_fetch), \
             patch.object(ghq_clean, "apply_rows", return_value=0) as apply:
            ghq_clean.main(["--apply", "--ghq-root", str(self.ghq), "--cache", str(self.cache)])
        [pruned] = apply.call_args.args[0]
        self.assertEqual((pruned.state, pruned.reason), ("protected", "local_only_commits=1"))
        self.assertNotIn(b"origin/feature", git(self.repo, "for-each-ref", "refs/remotes"))
        self.assertIn(b"origin/main", git(self.repo, "for-each-ref", "refs/remotes"))

    def test_failed_prune_is_not_a_candidate(self) -> None:
        git(self.repo, "config", "url./nonexistent/.insteadOf", "https://github.com/")
        row = ghq_clean.Row(ghq_clean.snapshot_repo(self.repo), self.metadata(archived=True), "candidate", "remote archived")
        [failed] = ghq_clean.prune_candidates([row], 14)
        self.assertEqual(failed.state, "unknown")
        self.assertIn("cannot prune tracking refs", failed.reason)

    def test_unpushed_work_protects_candidate_unless_explicitly_allowed(self) -> None:
        meta = self.metadata(archived=True)
        pushed = ghq_clean.snapshot_repo(self.repo)
        self.assertEqual(pushed.local_only_commits, 0)
        self.assertEqual(pushed.upstreamless_branches, ())
        self.assertEqual(ghq_clean.inspect_row(pushed, meta, 14, 2_000_000_000).state, "candidate")

        (self.repo / "tracked.txt").write_text("local only\n", encoding="utf-8")
        git(self.repo, "commit", "--quiet", "-am", "unpushed")
        local_only = ghq_clean.snapshot_repo(self.repo)
        self.assertEqual(local_only.local_only_commits, 1)
        row = ghq_clean.inspect_row(local_only, meta, 14, 2_000_000_000)
        self.assertEqual(row.state, "protected")
        self.assertEqual(row.reason, "local_only_commits=1")
        allowed = ghq_clean.inspect_row(local_only, meta, 14, 2_000_000_000, allow_unpushed=True)
        self.assertEqual(allowed.state, "candidate")

        git(self.repo, "reset", "--quiet", "--hard", "origin/main")
        git(self.repo, "branch", "wip")
        upstreamless = ghq_clean.snapshot_repo(self.repo)
        self.assertEqual(upstreamless.local_only_commits, 0)
        self.assertEqual(upstreamless.upstreamless_branches, ("wip",))
        row = ghq_clean.inspect_row(upstreamless, meta, 14, 2_000_000_000)
        self.assertEqual(row.state, "protected")
        self.assertEqual(row.reason, "upstreamless_branches=1")
        allowed = ghq_clean.inspect_row(upstreamless, meta, 14, 2_000_000_000, allow_unpushed=True)
        self.assertEqual(allowed.state, "candidate")

    def test_allow_unpushed_flag_reaches_inspect_and_apply(self) -> None:
        local = ghq_clean.snapshot_repo(self.repo)
        row = ghq_clean.Row(local, self.metadata(archived=True), "candidate", "remote archived")
        with patch.object(ghq_clean, "inspect", return_value=([row], 0, 0)) as inspect, \
             patch.object(ghq_clean, "prune_candidates", side_effect=lambda rows, *_: rows), \
             patch.object(ghq_clean, "apply_rows", return_value=0) as apply:
            status = ghq_clean.main(["--apply", "--allow-unpushed", "--ghq-root", str(self.ghq), "--cache", str(self.cache)])
        self.assertEqual(status, 0)
        self.assertTrue(inspect.call_args.kwargs["allow_unpushed"])
        self.assertTrue(apply.call_args.kwargs["allow_unpushed"])
        with patch.object(ghq_clean, "inspect", return_value=([row], 0, 0)) as inspect:
            ghq_clean.main(["--ghq-root", str(self.ghq), "--cache", str(self.cache)])
        self.assertFalse(inspect.call_args.kwargs["allow_unpushed"])

    def test_archived_candidate_and_recent_remote_push_override_local_old_commit(self) -> None:
        local = ghq_clean.snapshot_repo(self.repo)
        archived = ghq_clean.inspect_row(local, self.metadata(archived=True, pushed_at=1_999_900_000), 14, 2_000_000_000)
        self.assertEqual(archived.state, "candidate")
        recent = ghq_clean.inspect_row(local, self.metadata(pushed_at=1_999_900_000), 14, 2_000_000_000)
        self.assertEqual(recent.state, "retained")

    def test_stale_metadata_and_missing_remote_are_unknown(self) -> None:
        local = ghq_clean.snapshot_repo(self.repo)
        stale = ghq_clean.inspect_row(
            local,
            ghq_clean.Metadata("stale", True, 1, 1, "refresh failed"),
            14,
            2_000_000_000,
        )
        missing = ghq_clean.inspect_row(
            local,
            ghq_clean.Metadata("unknown", detail="remote missing or inaccessible"),
            14,
            2_000_000_000,
        )
        self.assertEqual(stale.state, "unknown")
        self.assertEqual(missing.state, "unknown")

    def test_metadata_cache_batches_unique_slugs_and_stale_cache_cannot_be_used_for_deletion(self) -> None:
        value = {
            "found": True,
            "nameWithOwner": "example/sample",
            "archived": True,
            "pushedAt": 946684800,
        }
        with patch.object(ghq_clean, "graphql_batch", return_value={"example/sample": value}) as fetch:
            first = ghq_clean.metadata_for(
                ["example/sample", "EXAMPLE/SAMPLE"], self.cache, 3600, 2_000_000_000
            )
        self.assertEqual(fetch.call_count, 1)
        self.assertEqual(first["example/sample"].state, "fresh")

        with patch.object(ghq_clean, "graphql_batch", side_effect=AssertionError("fresh cache should avoid API")):
            second = ghq_clean.metadata_for(["example/sample"], self.cache, 3600, 2_000_000_010)
        self.assertEqual(second["example/sample"].state, "fresh")

        with patch.object(ghq_clean, "graphql_batch", side_effect=ghq_clean.ScanError("offline")):
            third = ghq_clean.metadata_for(["example/sample"], self.cache, 3600, 2_000_004_000)
        self.assertEqual(third["example/sample"].state, "stale")
        self.assertEqual(
            ghq_clean.inspect_row(
                ghq_clean.snapshot_repo(self.repo), third["example/sample"], 14, 2_000_004_000
            ).state,
            "unknown",
        )
        with patch.object(ghq_clean, "graphql_batch", side_effect=AssertionError("failure backoff should avoid API")):
            fourth = ghq_clean.metadata_for(["example/sample"], self.cache, 3600, 2_000_004_001)
        self.assertEqual(fourth["example/sample"].state, "stale")
        self.assertEqual(self.cache.stat().st_mode & 0o777, 0o600)

    def test_null_push_time_does_not_poison_batch_or_repeat_api(self) -> None:
        payload = {"data": {
            "r0": {"nameWithOwner": "example/sample", "isArchived": False, "pushedAt": None},
            "r1": {"nameWithOwner": "example/other", "isArchived": False, "pushedAt": "2026-10-30T00:00:00Z"},
        }}
        slugs = ["example/sample", "example/other"]
        with patch.object(ghq_clean, "command", return_value=self.gh_result(payload)) as fetch:
            first = ghq_clean.metadata_for(slugs, self.cache, 3600, 2_000_000_000)
        self.assertEqual(fetch.call_count, 1)
        self.assertTrue(all(item.state == "fresh" for item in first.values()))
        self.assertIsNone(first["example/sample"].pushed_at)
        with patch.object(ghq_clean, "graphql_batch", side_effect=AssertionError("cache should avoid API")):
            second = ghq_clean.metadata_for(slugs, self.cache, 3600, 2_000_000_001)
        self.assertEqual(first, second)
        row = ghq_clean.inspect_row(ghq_clean.snapshot_repo(self.repo), second["example/sample"], 14, 2_000_000_001)
        self.assertEqual(row.state, "candidate")

    @staticmethod
    def gh_result(payload: object, returncode: int = 0) -> subprocess.CompletedProcess:
        stdout = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
        return subprocess.CompletedProcess(["gh"], returncode, stdout, b"")

    def test_partial_not_found_keeps_other_aliases_and_protects_failed_clone(self) -> None:
        slugs = [f"owner/repo-{index}" for index in range(25)]
        data = {
            f"r{index}": {"nameWithOwner": slug, "isArchived": True, "pushedAt": "2026-10-30T00:00:00Z"}
            for index, slug in enumerate(slugs)
        }
        data["r7"] = None
        payload = {"data": data, "errors": [{"type": "NOT_FOUND", "path": ["r7"], "message": "Could not resolve"}]}
        with patch.object(ghq_clean, "command", return_value=self.gh_result(payload, 1)) as fetch:
            first = ghq_clean.metadata_for(slugs, self.cache, 3600, 2_000_000_000)
        self.assertEqual(fetch.call_count, 1)
        self.assertEqual(first["owner/repo-7"].state, "unknown")
        self.assertEqual(sum(item.state == "fresh" for item in first.values()), 24)
        self.assertTrue(first["owner/repo-0"].archived)
        with patch.object(ghq_clean, "graphql_batch", side_effect=AssertionError("cache and cooldown should avoid API")):
            second = ghq_clean.metadata_for(slugs, self.cache, 3600, 2_000_000_001)
        self.assertEqual(second["owner/repo-7"].state, "unknown")
        self.assertEqual(sum(item.state == "fresh" for item in second.values()), 24)

    def test_partial_response_still_validates_identity_of_other_aliases(self) -> None:
        payload = {
            "data": {"r0": None, "r1": {"nameWithOwner": "evil/other", "isArchived": True, "pushedAt": None}},
            "errors": [{"type": "NOT_FOUND", "path": ["r0"]}],
        }
        with patch.object(ghq_clean, "command", return_value=self.gh_result(payload, 1)):
            result = ghq_clean.metadata_for(["example/sample", "example/other"], self.cache, 3600, 2_000_000_000)
        self.assertTrue(all(item.state == "unknown" for item in result.values()))

    def test_unattributed_or_non_not_found_errors_fail_whole_batch(self) -> None:
        good = {"nameWithOwner": "example/other", "isArchived": True, "pushedAt": None}
        cases = [
            ({"data": {"r0": None, "r1": good}, "errors": [{"type": "FORBIDDEN", "path": ["r0"]}]}, 1),
            ({"data": {"r0": None, "r1": good}, "errors": [{"type": "NOT_FOUND"}]}, 1),
            ({"data": {"r0": None, "r1": good}, "errors": [{"type": "NOT_FOUND", "path": ["r9"]}]}, 1),
            ({"data": {"r0": None, "r1": good}, "errors": [{"type": "NOT_FOUND", "path": ["r0"]}, {"message": "Bad credentials"}]}, 1),
            ({"message": "Bad credentials"}, 1),
            (b"not json", 1),
            ({"data": {"r0": None, "r1": good}}, 1),
        ]
        for payload, code in cases:
            with self.subTest(payload=payload):
                self.cache.unlink(missing_ok=True)
                with patch.object(ghq_clean, "command", return_value=self.gh_result(payload, code)):
                    result = ghq_clean.metadata_for(["example/sample", "example/other"], self.cache, 3600, 2_000_000_000)
                self.assertTrue(all(item.state == "unknown" for item in result.values()))

    def test_apply_aborts_when_recheck_returns_not_found_for_candidate(self) -> None:
        current = int(__import__("time").time())
        local = ghq_clean.snapshot_repo(self.repo)
        meta = ghq_clean.Metadata("fresh", True, current - 86400, current)
        row = ghq_clean.Row(local, meta, "candidate", "remote archived")
        payload = {"data": {"r0": None}, "errors": [{"type": "NOT_FOUND", "path": ["r0"]}]}
        with patch.object(ghq_clean, "command", return_value=self.gh_result(payload, 1)), \
             patch.object(ghq_clean, "inspect", side_effect=AssertionError("failed recheck must abort before inspect")), \
             patch.object(ghq_clean.sys.stdin, "isatty", return_value=True), \
             patch("builtins.input", return_value="REMOVE 1"):
            status = ghq_clean.apply_rows([row], self.ghq, 14, 86400, self.cache)
        self.assertEqual(status, 2)
        self.assertTrue(self.repo.exists())

    def test_metadata_fetch_is_chunked_to_bound_graphql_cost(self) -> None:
        slugs = [f"owner/repo-{index}" for index in range(26)]

        def response(batch):
            return {
                slug.casefold(): {
                    "found": True,
                    "nameWithOwner": slug,
                    "archived": False,
                    "pushedAt": 1_999_000_000,
                }
                for slug in batch
            }

        with patch.object(ghq_clean, "graphql_batch", side_effect=response) as fetch:
            result = ghq_clean.metadata_for(slugs, self.cache, 3600, 2_000_000_000)
        self.assertEqual(fetch.call_count, 2)
        self.assertEqual([len(call.args[0]) for call in fetch.call_args_list], [25, 1])
        self.assertEqual(len(result), 26)

    def test_null_remote_result_is_cached_as_unknown(self) -> None:
        with patch.object(ghq_clean, "graphql_batch", return_value={"example/sample": None}) as fetch:
            first = ghq_clean.metadata_for(["example/sample"], self.cache, 3600, 2_000_000_000)
        with patch.object(ghq_clean, "graphql_batch", side_effect=AssertionError("negative cache should be reused")):
            second = ghq_clean.metadata_for(["example/sample"], self.cache, 3600, 2_000_000_001)
        self.assertEqual(fetch.call_count, 1)
        self.assertEqual(first["example/sample"].state, "unknown")
        self.assertEqual(second["example/sample"].state, "unknown")

    def test_metadata_failure_without_cache_uses_cooldown(self) -> None:
        with patch.object(ghq_clean, "graphql_batch", side_effect=ghq_clean.ScanError("offline")) as fetch:
            first = ghq_clean.metadata_for(["example/sample"], self.cache, 3600, 2_000_000_000)
        with patch.object(ghq_clean, "graphql_batch", side_effect=AssertionError("failure cooldown should avoid API")):
            second = ghq_clean.metadata_for(["example/sample"], self.cache, 3600, 2_000_000_001)
        self.assertEqual(fetch.call_count, 1)
        self.assertEqual(first["example/sample"].state, "unknown")
        self.assertEqual(second["example/sample"].state, "unknown")

    def test_cache_write_does_not_change_existing_parent_permissions(self) -> None:
        parent = self.base / "existing-cache-dir"
        parent.mkdir()
        parent.chmod(0o755)
        value = {
            "found": True,
            "nameWithOwner": "example/sample",
            "archived": False,
            "pushedAt": 1_999_000_000,
        }
        with patch.object(ghq_clean, "graphql_batch", return_value={"example/sample": value}):
            ghq_clean.metadata_for(["example/sample"], parent / "metadata.json", 3600, 2_000_000_000)
        self.assertEqual(parent.stat().st_mode & 0o777, 0o755)

    def test_apply_fixture_removes_only_confirmed_temporary_clone_and_never_uses_force(self) -> None:
        current = int(__import__("time").time())
        local = ghq_clean.snapshot_repo(self.repo)
        meta = ghq_clean.Metadata("fresh", True, current - 86400, current)
        row = ghq_clean.Row(local, meta, "candidate", "remote archived")
        with patch.object(ghq_clean, "inspect", return_value=([row], 0, 0)), \
             patch.object(ghq_clean, "metadata_for", return_value={"example/sample": meta}), \
             patch.object(ghq_clean.sys.stdin, "isatty", return_value=True), \
             patch("builtins.input", return_value="REMOVE 1"):
            status = ghq_clean.apply_rows([row], self.ghq, 14, 86400, self.cache)
        self.assertEqual(status, 0)
        self.assertFalse(self.repo.exists())

    def test_apply_aborts_if_remote_metadata_changes_after_confirmation(self) -> None:
        current = int(__import__("time").time())
        local = ghq_clean.snapshot_repo(self.repo)
        old = ghq_clean.Row(local, ghq_clean.Metadata("fresh", True, current - 86400, current), "candidate", "remote archived")
        changed = ghq_clean.Row(local, ghq_clean.Metadata("fresh", True, current - 172800, current), "candidate", "remote archived")
        with patch.object(ghq_clean, "inspect", return_value=([changed], 0, 0)), \
             patch.object(ghq_clean, "metadata_for", return_value={"example/sample": changed.metadata}), \
             patch.object(ghq_clean.sys.stdin, "isatty", return_value=True), \
             patch("builtins.input", return_value="REMOVE 1"):
            status = ghq_clean.apply_rows([old], self.ghq, 14, 86400, self.cache)
        self.assertEqual(status, 2)
        self.assertTrue(self.repo.exists())

    def test_apply_keeps_clone_if_proxy_rewrite_changes_before_removal(self) -> None:
        hub = "http://127.0.0.1:9300/"
        git(self.repo, "config", f"url.{hub}.insteadOf", "https://github.com/")
        local = ghq_clean.snapshot_repo(self.repo)
        self.assertEqual(local.slug, "example/sample")
        meta = self.metadata(archived=True, fetched_at=int(ghq_clean.time.time()))
        row = ghq_clean.inspect_row(local, meta, 14, meta.fetched_at)
        self.assertEqual(row.state, "candidate")

        def change_rewrite(*args, **kwargs):
            git(self.repo, "config", f"url.{hub}different/.insteadOf", "https://github.com/example/")
            return [row], 0, 0

        with patch.object(ghq_clean, "inspect", side_effect=change_rewrite), \
             patch.object(ghq_clean, "metadata_for", return_value={"example/sample": meta}), \
             patch.object(ghq_clean.sys.stdin, "isatty", return_value=True), \
             patch("builtins.input", return_value="REMOVE 1"):
            status = ghq_clean.apply_rows([row], self.ghq, 14, 86400, self.cache)
        self.assertEqual(status, 1)
        self.assertTrue(self.repo.exists())

    def test_apply_aborts_if_same_timestamp_amend_changes_head_or_refs(self) -> None:
        current = int(__import__("time").time())
        self.unpush(self.repo)
        old_local = ghq_clean.snapshot_repo(self.repo)
        meta = ghq_clean.Metadata("fresh", True, current - 86400, current)
        old = ghq_clean.Row(old_local, meta, "candidate", "remote archived")
        amended_state = []
        real_inspect = ghq_clean.inspect

        def amend_then_inspect(root, days, ttl_seconds, cache_path, **kwargs):
            timestamp = dt.datetime.fromtimestamp(old_local.latest_commit, tz=dt.timezone.utc).isoformat()
            env = os.environ.copy()
            env.update({"GIT_AUTHOR_DATE": timestamp, "GIT_COMMITTER_DATE": timestamp})
            git(self.repo, "commit", "--amend", "--quiet", "-m", "same timestamp amendment", env=env)
            kwargs["metadata_override"] = {"example/sample": meta}
            rows, linked_count, nonrepo_count = real_inspect(root, days, ttl_seconds, cache_path, **kwargs)
            amended_state.append(rows[0].local)
            self.assertEqual(rows[0].state, "candidate")
            return rows, linked_count, nonrepo_count

        with patch.object(ghq_clean, "metadata_for", return_value={"example/sample": meta}), \
             patch.object(ghq_clean, "inspect", side_effect=amend_then_inspect), \
             patch.object(ghq_clean.sys.stdin, "isatty", return_value=True), \
             patch("builtins.input", return_value="REMOVE 1"):
            status = ghq_clean.apply_rows([old], self.ghq, 14, 86400, self.cache, allow_unpushed=True)
        self.assertEqual(status, 2)
        self.assertEqual(old_local.latest_commit, amended_state[0].latest_commit)
        self.assertEqual(old_local.local_only_commits, amended_state[0].local_only_commits)
        self.assertEqual(old_local.upstreamless_branches, amended_state[0].upstreamless_branches)
        self.assertNotEqual(old_local.head_oid, amended_state[0].head_oid)
        self.assertNotEqual(old_local.ref_oids, amended_state[0].ref_oids)
        self.assertTrue(self.repo.exists())

    def test_apply_aborts_when_forced_metadata_refresh_is_stale(self) -> None:
        current = int(__import__("time").time())
        local = ghq_clean.snapshot_repo(self.repo)
        meta = ghq_clean.Metadata("fresh", True, current - 86400, current)
        row = ghq_clean.Row(local, meta, "candidate", "remote archived")
        stale = ghq_clean.Metadata("stale", True, current - 86400, current - 7200, "refresh failed")
        with patch.object(ghq_clean, "metadata_for", return_value={"example/sample": stale}), \
             patch.object(ghq_clean, "inspect", side_effect=AssertionError("stale refresh must abort before inspect")), \
             patch.object(ghq_clean.sys.stdin, "isatty", return_value=True), \
             patch("builtins.input", return_value="REMOVE 1"):
            status = ghq_clean.apply_rows([row], self.ghq, 14, 86400, self.cache)
        self.assertEqual(status, 2)
        self.assertTrue(self.repo.exists())

    def test_default_dry_run_does_not_enter_apply_path(self) -> None:
        local = ghq_clean.snapshot_repo(self.repo)
        row = ghq_clean.Row(local, self.metadata(archived=True), "candidate", "remote archived")
        with patch.object(ghq_clean, "inspect", return_value=([row], 0, 0)), \
             patch.object(ghq_clean, "apply_rows", side_effect=AssertionError("dry-run called apply")):
            status = ghq_clean.main(["--ghq-root", str(self.ghq), "--cache", str(self.cache)])
        self.assertEqual(status, 0)
        self.assertTrue(self.repo.exists())


if __name__ == "__main__":
    unittest.main()

