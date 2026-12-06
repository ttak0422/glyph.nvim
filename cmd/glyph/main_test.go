package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestParseStatus(t *testing.T) {
	status, err := parseStatus("## main...origin/main [ahead 1]\x00MM x\x00R  new name\x00old name\x00UU conflict\x00?? \xff\x00")
	if err != nil {
		t.Fatal(err)
	}
	entry := func(section string, index int) map[string]any {
		return status[section].([]any)[index].(map[string]any)
	}
	if status["branch"] != "main...origin/main [ahead 1]" ||
		!reflect.DeepEqual(entry("staged", 0), entry("worktree", 0)) ||
		entry("staged", 1)["old"] != "old name" || entry("staged", 1)["path"] != "new name" ||
		entry("conflicts", 0)["path"] != "conflict" || entry("untracked", 0)["path_b64"] != "/w==" {
		t.Fatalf("unexpected status: %#v", status)
	}
	for _, bad := range []string{"", "## main\x00?? not terminated", "## main\x00R  new\x00"} {
		if _, err := parseStatus(bad); err == nil {
			t.Fatalf("accepted incomplete data: %q", bad)
		}
	}
}

func TestGitReads(t *testing.T) {
	root := t.TempDir()
	ctx := context.Background()
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	t.Setenv("GIT_DIR", filepath.Join(root, "unrelated"))
	t.Setenv("GIT_AUTHOR_NAME", "原作者")
	t.Setenv("GIT_COMMITTER_NAME", "Fixture Committer")
	t.Setenv("GIT_AUTHOR_DATE", "2020-01-01T03:00:00+00:00")
	t.Setenv("GIT_COMMITTER_DATE", "2026-12-06T13:57:00+09:00")
	git := func(args ...string) {
		t.Helper()
		r, err := runGit(ctx, root, nil, args...)
		if err != nil || r.code != 0 {
			t.Fatalf("%v: %+v %v", args, r, err)
		}
	}
	git("init", "-b", "main")
	rows, err := readLog(ctx, root, 10)
	if err != nil || len(rows) != 0 {
		t.Fatalf("unborn log: %v %v", rows, err)
	}
	git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "日本語")
	rows, err = readLog(ctx, root, 10)
	if err != nil || len(rows) != 1 {
		t.Fatalf("log: %v %v", rows, err)
	}
	row := rows[0].(map[string]any)
	if row["subject"] != "日本語" || row["author"] != "原作者" ||
		row["date"] != "1577847600" || !strings.Contains(row["refs"].(string), "main") {
		t.Fatalf("commit metadata: %+v", row)
	}
}

func TestGitTimeoutReleasesIndexLock(t *testing.T) {
	root := t.TempDir()
	ctx := context.Background()
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	git := func(args ...string) {
		t.Helper()
		r, err := runGit(ctx, root, nil, args...)
		if err != nil || r.code != 0 {
			t.Fatalf("%v: %+v %v", args, r, err)
		}
	}
	write := func(path, content string, mode os.FileMode) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(root, path), []byte(content), mode); err != nil {
			t.Fatal(err)
		}
	}
	git("init", "-b", "main")
	write(".gitattributes", "a.txt filter=slow\n", 0o600)
	write("a.txt", "a\n", 0o600)
	write("filter.sh", "#!/bin/sh\n[ -f .git/index.lock ] || exit 1\n: > filter-started\ntrap '' TERM\necho \"$$\" > filter-pid\nexec sleep 30\n", 0o700)
	git("config", "filter.slow.clean", "./filter.sh")
	git("config", "filter.slow.required", "true")
	deadline, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	_, err := runGit(deadline, root, nil, "add", "--", "a.txt")
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("add did not time out: %v", err)
	}
	if _, err := os.Stat(filepath.Join(root, "filter-started")); err != nil {
		t.Fatalf("filter did not start while holding index lock: %v", err)
	}
	if _, err := os.Stat(filepath.Join(root, ".git", "index.lock")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("index lock survived timeout: %v", err)
	}
	// The filter deliberately ignored SIGTERM. Don't leave it running
	// after Git's own lock cleanup has already succeeded.
	rawPID, err := os.ReadFile(filepath.Join(root, "filter-pid"))
	if err != nil {
		t.Fatal(err)
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(rawPID)))
	if err != nil || pid <= 1 {
		t.Fatalf("invalid filter pid: %q", rawPID)
	}
	stopped := time.Now().Add(2 * time.Second)
	for !errors.Is(syscall.Kill(pid, 0), syscall.ESRCH) {
		// Linux containers may run with a PID 1 that does not reap
		// orphaned zombies. A zombie is dead and cannot hold resources.
		stat, _ := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid))
		if _, after, ok := strings.Cut(string(stat), ") "); ok && strings.HasPrefix(after, "Z ") {
			break
		}
		if time.Now().After(stopped) {
			t.Fatal("TERM-resistant filter survived Git timeout")
		}
		time.Sleep(10 * time.Millisecond)
	}
	git("config", "filter.slow.clean", "cat")
	git("add", "--", "a.txt")
}

func TestUnbornHistoryWithoutModernShowRef(t *testing.T) {
	actual, err := exec.LookPath("git")
	if err != nil {
		t.Fatal(err)
	}
	root, bin := t.TempDir(), t.TempDir()
	t.Setenv("LEGACY_GIT_TEST_REAL", actual)
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	shim := "#!/bin/sh\nfor arg do\n [ \"$arg\" != --exists ] || exit 129\ndone\nexec \"$LEGACY_GIT_TEST_REAL\" \"$@\"\n"
	if err := os.WriteFile(filepath.Join(bin, "git"), []byte(shim), 0o700); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	r, err := runGit(ctx, root, nil, "init", "-b", "main")
	if err != nil || r.code != 0 {
		t.Fatalf("init: %+v %v", r, err)
	}
	log, err := readLog(ctx, root, 10)
	if err != nil || len(log) != 0 {
		t.Fatalf("unborn log: %v %v", log, err)
	}
	graph, err := readGraph(ctx, root, "HEAD", "not-yet-present.txt", 10)
	if err != nil || len(graph) != 0 {
		t.Fatalf("unborn graph: %v %v", graph, err)
	}
	broken := filepath.Join(root, ".git", "refs", "heads", "main")
	if err := os.WriteFile(broken, []byte("not a valid ref\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := readLog(ctx, root, 10); err == nil {
		t.Fatal("broken HEAD was treated as unborn")
	}
	if _, err := readGraph(ctx, root, "HEAD", "", 10); err == nil {
		t.Fatal("broken graph HEAD was treated as unborn")
	}
}

func TestLiteralPathsDoNotLeakIntoHooks(t *testing.T) {
	root := t.TempDir()
	ctx := context.Background()
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	t.Setenv("GIT_LITERAL_PATHSPECS", "1")
	git := func(args ...string) string {
		t.Helper()
		r, err := runGit(ctx, root, nil, args...)
		if err != nil || r.code != 0 {
			t.Fatalf("%v: %+v %v", args, r, err)
		}
		return strings.TrimSpace(r.out)
	}
	git("init", "-b", "main")
	git("config", "user.name", "Fixture")
	git("config", "user.email", "fixture@example.invalid")
	git("config", "commit.gpgsign", "false")
	for _, path := range []string{"target[1].go", "target1.go"} {
		if err := os.WriteFile(filepath.Join(root, path), []byte("package main\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	git("add", "--", "target[1].go")
	if got := git("diff", "--cached", "--name-only"); got != "target[1].go" {
		t.Fatalf("Git did not stage exactly the literal path: %q", got)
	}
	hook := "#!/bin/sh\n[ \"$(git diff --cached --name-only -- '*.go')\" = 'target[1].go' ]\n"
	if err := os.WriteFile(filepath.Join(root, ".git", "hooks", "pre-commit"), []byte(hook), 0o700); err != nil {
		t.Fatal(err)
	}
	git("commit", "-m", "Hook must see Go files")
}
