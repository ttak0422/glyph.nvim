package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestStashPopSharedWorktrees(t *testing.T) {
	ctx := context.Background()
	base := t.TempDir()
	linked := filepath.Join(t.TempDir(), "linked")
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	git := func(root string, args ...string) string {
		t.Helper()
		r, err := runGit(ctx, root, nil, args...)
		if err != nil || r.code != 0 {
			t.Fatalf("%v: %+v %v", args, r, err)
		}
		return r.out
	}
	write := func(root, value string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(root, "tracked"), []byte(value), 0600); err != nil {
			t.Fatal(err)
		}
	}
	git(base, "init", "-b", "main")
	git(base, "config", "user.name", "Fixture")
	git(base, "config", "user.email", "fixture@example.invalid")
	git(base, "config", "commit.gpgsign", "false")
	write(base, "base\n")
	git(base, "add", "tracked")
	git(base, "commit", "-m", "base")
	git(base, "worktree", "add", "-b", "linked", linked)
	write(base, "unrelated\n")
	git(base, "stash", "push", "-m", "unrelated")
	unrelated := git(base, "rev-parse", "stash@{0}")
	write(base, "selected\n")
	git(base, "stash", "push", "-m", "selected")
	selected := strings.TrimSpace(git(base, "rev-parse", "stash@{0}"))
	snapshot := git(base, "stash", "list", "-z", "--format=%gd%x00%H%x00%gs")
	const ref = "stash@{0}"

	if err := withStashLock(ctx, base, func() error {
		_, err := popStash(ctx, linked, ref, selected, snapshot)
		if err == nil || !strings.Contains(err.Error(), "Another Glyph stash operation") {
			t.Fatalf("linked Pop did not honor common lock: %v", err)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if warning, err := popStash(ctx, base, ref, selected, snapshot); warning != "" || err != nil {
		t.Fatalf("pop: %s %v", warning, err)
	}
	if _, err := popStash(ctx, linked, ref, selected, snapshot); err == nil || !strings.Contains(err.Error(), "stash list changed") {
		t.Fatalf("accepted stale worktree selection: %v", err)
	}
	if got := git(linked, "stash", "list", "--format=%H"); got != unrelated {
		t.Fatalf("unrelated stash lost: %q, want %q", got, unrelated)
	}
	if got, err := os.ReadFile(filepath.Join(linked, "tracked")); err != nil || string(got) != "base\n" {
		t.Fatalf("rejected Pop changed linked worktree: %q %v", got, err)
	}
}
