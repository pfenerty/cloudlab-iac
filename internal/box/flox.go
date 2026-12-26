package box

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"

	"github.com/BurntSushi/toml"
)

// floxIncludes is the directories a Flox environment includes by path
// (`[include] environments = [{ dir = "../common" }]`), as written: relative
// to the checkout, or absolute. A checkout without a manifest has none.
func floxIncludes(manifest string) ([]string, error) {
	data, err := os.ReadFile(manifest)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var m struct {
		Include struct {
			Environments []struct {
				Dir string `toml:"dir"`
			} `toml:"environments"`
		} `toml:"include"`
	}
	if err := toml.Unmarshal(data, &m); err != nil {
		return nil, err
	}
	var dirs []string
	for _, e := range m.Include.Environments {
		if e.Dir != "" {
			dirs = append(dirs, e.Dir)
		}
	}
	return dirs, nil
}

// floxManifest is a checkout's Flox manifest path.
func floxManifest(top string) string {
	return filepath.Join(top, ".flox", "env", "manifest.toml")
}

// resolvePath is realpath -m: p made absolute against base and cleaned, with
// symlinks resolved as far as the path exists.
func resolvePath(base, p string) string {
	if !filepath.IsAbs(p) {
		p = filepath.Join(base, p)
	}
	p = filepath.Clean(p)
	if r, err := filepath.EvalSymlinks(p); err == nil {
		return r
	}
	return p
}
