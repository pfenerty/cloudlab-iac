package box

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/pfenerty/cloudlab-iac/internal/config"
)

// sampleConfig is the Terraform render the config package tests use.
func sampleConfig(t *testing.T) *config.Config {
	t.Helper()
	data, err := os.ReadFile("../config/testdata/sample.json")
	if err != nil {
		t.Fatal(err)
	}
	cfg, err := config.Parse(data, config.Options{Strict: true})
	if err != nil {
		t.Fatal(err)
	}
	return cfg
}

// response is what a faked command prints and how it exits.
type response struct {
	out string
	err error
}

// fakeBox is a Box with its processes, users and filesystem faked: files
// live under a temporary Root, and commands answer from a table keyed by
// their command line.
type fakeBox struct {
	*Box
	t        *testing.T
	out, err bytes.Buffer
	answers  map[string]response
	runs     []string
	runEnvs  map[string][]string
	stdins   map[string]string
	execArgv []string
	execEnv  []string
	chdir    string
}

var errExit1 = errors.New("exit status 1")

func newFakeBox(t *testing.T, u User) *fakeBox {
	t.Helper()
	f := &fakeBox{t: t, answers: map[string]response{}, runEnvs: map[string][]string{}, stdins: map[string]string{}}
	f.Box = &Box{
		Root:    t.TempDir(),
		Self:    "/usr/local/bin/devbox",
		User:    u,
		Environ: []string{"PATH=/usr/local/bin:/usr/bin:/bin", "HOME=" + u.Home, "TERM=xterm"},
		Stdin:   strings.NewReader(""),
		Stdout:  &f.out,
		Stderr:  &f.err,
		Run: func(_ context.Context, c Cmd) error {
			line := strings.TrimSpace(c.Name + " " + strings.Join(c.Args, " "))
			f.runs = append(f.runs, line)
			f.runEnvs[line] = c.Env
			if c.Stdin != nil {
				b, _ := io.ReadAll(c.Stdin)
				f.stdins[line] = string(b)
			}
			a, ok := f.answers[line]
			if !ok {
				return nil
			}
			if c.Stdout != nil {
				io.WriteString(c.Stdout, a.out)
			}
			return a.err
		},
		Exec: func(argv, env []string) error {
			f.execArgv, f.execEnv = argv, env
			return nil
		},
		LookupUser: func(name string) (User, error) {
			return User{}, fmt.Errorf("no user %s", name)
		},
		Chdir: func(d string) error { f.chdir = d; return nil },
		HTTP:  http.DefaultClient,
		Now:   func() time.Time { return time.Date(2026, 12, 26, 12, 0, 0, 0, time.UTC) },
		Sleep: func(time.Duration) {},
	}
	return f
}

func (f *fakeBox) withConfig(cfg *config.Config) *fakeBox {
	f.cfg = cfg
	return f
}

func (f *fakeBox) answer(line, out string, err error) { f.answers[line] = response{out, err} }

// file writes a file under Root.
func (f *fakeBox) file(path, content string, mode os.FileMode) {
	f.t.Helper()
	p := f.Path(path)
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		f.t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(content), mode); err != nil {
		f.t.Fatal(err)
	}
}

func (f *fakeBox) read(path string) string {
	f.t.Helper()
	b, err := os.ReadFile(f.Path(path))
	if err != nil {
		f.t.Fatal(err)
	}
	return string(b)
}

func (f *fakeBox) ran(line string) bool {
	for _, r := range f.runs {
		if r == line {
			return true
		}
	}
	return false
}

func (f *fakeBox) main(name string, args ...string) int {
	return Main(context.Background(), f.Box, name, args)
}

var (
	dev       = User{Name: "dev", UID: 2000, Home: "/home/dev", Groups: []string{"dev"}}
	agentMain = User{Name: "agent-main", UID: 2001, Home: "/home/agent-main", Groups: []string{"agent-main", "agents"}}
	root      = User{Name: "root", UID: 0, Home: "/root", Groups: []string{"root"}}
)

// sts is a fake Octo STS.
type sts struct {
	*httptest.Server
	hits  int
	query []string
	auth  []string
}

func newSTS(t *testing.T, status int, body string) *sts {
	s := &sts{}
	s.Server = httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		s.hits++
		s.query = append(s.query, r.URL.RawQuery)
		s.auth = append(s.auth, r.Header.Get("Authorization"))
		w.WriteHeader(status)
		io.WriteString(w, body)
	}))
	t.Cleanup(s.Close)
	return s
}

func (f *fakeBox) withSTS(s *sts) *fakeBox {
	f.cfg.GitHub.STSURL = s.URL
	f.HTTP = s.Client()
	return f
}

func TestMainDispatch(t *testing.T) {
	f := newFakeBox(t, dev)
	if code := f.main("nope"); code != 2 || !strings.Contains(f.err.String(), "devbox-agent") {
		t.Errorf("exit %d: %s", code, f.err.String())
	}
	for _, n := range Names() {
		if Helpers[n] == nil {
			t.Errorf("%s has no implementation", n)
		}
	}
}
