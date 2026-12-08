package main

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"os"
	"regexp"
	"strings"
	"syscall"

	"github.com/Shougo/goda.vim/sdk"
)

var (
	stashRef = regexp.MustCompile("^stash@[{][0-9]+[}]$")
	stashOID = regexp.MustCompile("^([0-9a-f]{40}|[0-9a-f]{64})$")
)

// An advisory lock on the common directory's inode gives Glyph a shared lock
// across linked worktrees and editor processes without leaving a stale lockfile.
func withStashLock(ctx context.Context, root string, fn func() error) error {
	r, err := runGit(ctx, root, nil, "rev-parse", "--path-format=absolute", "--git-common-dir")
	if err != nil {
		return err
	}
	if r.code != 0 {
		return r.failure()
	}
	dir, err := os.Open(strings.TrimSuffix(r.out, "\n"))
	if err != nil {
		return fmt.Errorf("open Git common directory: %w", err)
	}
	defer dir.Close()
	if err := syscall.Flock(int(dir.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		if errors.Is(err, syscall.EWOULDBLOCK) {
			return errors.New("Another Glyph stash operation is running; reopen the stash menu to retry")
		}
		return fmt.Errorf("lock Glyph stash stack: %w", err)
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	return fn()
}

func stashPopRequest(ctx context.Context, raw []any) (any, error) {
	var root, ref, oid, encoded string
	if err := sdk.DecodeArgs(raw, &root, &ref, &oid, &encoded); err != nil {
		return nil, err
	}
	snapshot, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return nil, err
	}
	return popStash(ctx, root, ref, oid, string(snapshot))
}

// An empty warning means apply and drop both succeeded. After apply succeeds,
// an uncertain or failed drop is a warning, not an invitation to apply again.
func popStash(ctx context.Context, root, ref, oid, snapshot string) (warning string, err error) {
	if !stashRef.MatchString(ref) || !stashOID.MatchString(oid) {
		return "", errors.New("invalid stash selection")
	}
	fields := strings.Split(snapshot, "\x00")
	found := false
	for i := 0; i+2 < len(fields)-1; i += 3 {
		if fields[i] == ref && fields[i+1] == oid {
			found = true
			break
		}
	}
	if !found || fields[len(fields)-1] != "" || (len(fields)-1)%3 != 0 {
		return "", errors.New("invalid stash snapshot")
	}

	read := func() (string, error) {
		r, err := runGit(ctx, root, nil, "stash", "list", "-z", "--format=%gd%x00%H%x00%gs")
		if err == nil && r.code != 0 {
			err = r.failure()
		}
		return r.out, err
	}
	err = withStashLock(ctx, root, func() error {
		current, err := read()
		if err != nil {
			return err
		}
		if current != snapshot {
			return errors.New("The stash list changed; reopen the stash menu before popping")
		}
		r, err := runGit(ctx, root, nil, "stash", "apply", "--index", "--", oid)
		if err != nil {
			return err
		}
		if r.code != 0 {
			if out := strings.TrimSpace(r.out + "\n" + r.diagnostic); out != "" {
				return errors.New(out)
			}
			return r.failure()
		}
		current, err = read()
		if err != nil || current != snapshot {
			warning = "Applied the stash, but did not remove it: the stash list changed or could not be verified"
			return nil
		}
		// Git has no atomic compare-and-delete for a reflog position. This
		// serializes Glyph writers; external Git does not take our lock.
		r, err = runGit(ctx, root, nil, "stash", "drop", "--", ref)
		if err == nil && r.code != 0 {
			err = r.failure()
		}
		if err != nil {
			warning = "Applied the stash, but could not confirm removal: " + err.Error()
		}
		return nil
	})
	return warning, err
}
